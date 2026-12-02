import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOPosix
@testable import ProxyMirrorCore

/// Runs the production stream handler and pool over real HTTP/2 sockets. The
/// first response ends while the downstream POST request remains half-open.
@MainActor
func checkHTTP2EarlyResponseLifecycle(_ test: CoreAssertions) throws {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    defer { try? group.syncShutdownGracefully() }
    let engine = ProxyEngine()
    engine.recordingEnabled = false
    defer { try? engine.group.syncShutdownGracefully() }
    let previous = InterceptionConfig.shared.h2cUpstream.value
    InterceptionConfig.shared.h2cUpstream.set(H2CUpstreamConfig(enabled: true, hosts: ["127.0.0.1"]))
    defer { InterceptionConfig.shared.h2cUpstream.set(previous) }

    let connections = LockedBox(0)
    let rejectedStreamClosed = NSBox<Void>()
    let stalledStreamClosed = NSBox<Void>()
    let origin = try waitForNativeCheck(ServerBootstrap(group: group).childChannelInitializer { parent in
        connections.set(connections.value + 1) // the fixture has one event loop
        let settings = nioDefaultSettings + [HTTP2Setting(parameter: .initialWindowSize, value: 256)]
        return parent.configureHTTP2Pipeline(mode: .server, initialLocalSettings: settings, targetWindowSize: 256, inboundStreamInitializer: { child in
            child.eventLoop.makeCompletedFuture {
                try child.pipeline.syncOperations.addHandlers([HTTP2FramePayloadToHTTP1ServerCodec(),
                    EarlyResponseOrigin(closed: rejectedStreamClosed, stalled: stalledStreamClosed)])
            }
        }).map { _ in () }
    }.bind(host: "127.0.0.1", port: 0))
    defer { try? waitForNativeCheck(origin.close()) }
    let host = "early.lifecycle.test"
    let rules = RulesSnapshot(mapRemote: [ProxyRule(pattern: "*", target: "http://127.0.0.1:\(origin.localAddress!.port!)")])
    let poolReady = NSBox<NativePoolReference>()
    let proxy = try nativeHTTP2Listener(group: group, engine: engine, host: host, rules: rules,
                                        responseIdleTimeout: .milliseconds(500)) { channel, pool in
        poolReady.store(NativePoolReference(channel: channel, pool: pool))
    }
    defer { try? waitForNativeCheck(proxy.close()) }
    let client = try NativeHTTP2Client(group: group, port: proxy.localAddress!.port!)
    defer { try? waitForNativeCheck(client.channel.close()) }
    let pool = try poolReady.wait()

    let rejected = NativeResponseCollector()
    let upload = try client.open(rejected)
    let post = NIOHTTP1.HTTPRequestHead(version: .http1_1, method: .POST, uri: "/reject",
        headers: NIOHTTP1.HTTPHeaders([("host", host)]))
    try waitForNativeCheck(upload.writeAndFlush(HTTPClientRequestPart.head(post)))
    try waitForNativeCheck(upload.writeAndFlush(HTTPClientRequestPart.body(.byteBuffer(ByteBuffer(string: "unfinished upload")))))
    test.equal(try rejected.response.wait().get().status.code, 413, "HTTP/2 early rejection reaches the client before upload end")
    try rejectedStreamClosed.wait(timeout: 5)
    test.equal(try waitForNativeCheck(pool.channel.eventLoop.submit { pool.pool.activeStreamCount }), 0,
               "HTTP/2 final response releases the upstream stream slot before downstream upload ends")

    // The request END_STREAM arrives after the final response. It must neither
    // reopen the old upstream half nor close its reusable parent connection.
    try waitForNativeCheck(upload.writeAndFlush(HTTPClientRequestPart.end(nil)))
    try waitForNativeCheck(upload.closeFuture)
    let next = NativeResponseCollector()
    let stream = try client.open(next)
    let get = NIOHTTP1.HTTPRequestHead(version: .http1_1, method: .GET, uri: "/next",
                                      headers: NIOHTTP1.HTTPHeaders([("host", host)]))
    try waitForNativeCheck(stream.writeAndFlush(HTTPClientRequestPart.head(get)))
    try waitForNativeCheck(stream.writeAndFlush(HTTPClientRequestPart.end(nil)))
    test.equal(try next.response.wait().get().status.code, 200, "HTTP/2 next stream succeeds after an early upload rejection")
    try waitForNativeCheck(stream.closeFuture)
    test.equal(connections.value, 1, "HTTP/2 early upload cancellation preserves the upstream parent for reuse")
    test.equal(try waitForNativeCheck(pool.channel.eventLoop.submit { pool.pool.activeStreamCount }), 0,
               "HTTP/2 normal completion also returns the acquired pool slot")

    for path in ["/held-upload", "/held-duplex"] {
        let held = NativeResponseCollector()
        let heldStream = try client.open(held)
        var heldPost = post
        heldPost.uri = path
        let uploadBody = ByteBuffer(bytes: Array(repeating: UInt8(42), count: 4096))
        try waitForNativeCheck(heldStream.writeAndFlush(HTTPClientRequestPart.head(heldPost)))
        try waitForNativeCheck(heldStream.writeAndFlush(HTTPClientRequestPart.body(.byteBuffer(uploadBody))))
        try waitForNativeCheck(heldStream.writeAndFlush(HTTPClientRequestPart.end(nil)))
        let heldResult = try held.response.wait(timeout: 4).get()
        test.equal(heldResult.status.code, 200, "\(path) completes after flow control releases request END_STREAM")
    }

    let stalled = try client.open(NativeResponseCollector())
    var stalledGet = get
    stalledGet.uri = "/stalled"
    try waitForNativeCheck(stalled.writeAndFlush(HTTPClientRequestPart.head(stalledGet)))
    try waitForNativeCheck(stalled.writeAndFlush(HTTPClientRequestPart.end(nil)))
    try waitForNativeCheck(stalled.closeFuture, timeout: 4)
    try stalledStreamClosed.wait(timeout: 4)
    test.equal(try waitForNativeCheck(pool.channel.eventLoop.submit { pool.pool.activeStreamCount }), 0,
               "An upstream that stalls after its response head releases its stream")

    let events = NativeResponseCollector()
    let streamEvents = try client.open(events)
    var eventsGet = get
    eventsGet.uri = "/events"
    try waitForNativeCheck(streamEvents.writeAndFlush(HTTPClientRequestPart.head(eventsGet)))
    try waitForNativeCheck(streamEvents.writeAndFlush(HTTPClientRequestPart.end(nil)))
    test.equal(try events.response.wait(timeout: 4).get().status.code, 200, "Quiet HTTP/2 SSE survives the body idle interval")
}

private struct NativePoolReference: @unchecked Sendable {
    let channel: Channel
    let pool: HTTP2UpstreamPool
}

private final class EarlyResponseOrigin: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart
    private let closed: NSBox<Void>
    private let stalled: NSBox<Void>
    private var heldUploadBytes: Int?
    private var repliedEarly = false

    init(closed: NSBox<Void>, stalled: NSBox<Void>) {
        self.closed = closed
        self.stalled = stalled
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let part = unwrapInboundIn(data)
        if let received = heldUploadBytes {
            switch part {
            case .body(let bytes): heldUploadBytes = received + bytes.readableBytes
            case .end:
                guard received == 4096 else { context.close(promise: nil); return }
                if !repliedEarly {
                    context.write(wrapOutboundOut(.head(.init(version: .http1_1, status: .ok))), promise: nil)
                }
                context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
            case .head: break
            }
            return
        }
        guard case .head(let request) = part else { return }
        if request.uri == "/held-upload" || request.uri == "/held-duplex" {
            heldUploadBytes = 0
            repliedEarly = request.uri == "/held-duplex"
            if repliedEarly {
                context.writeAndFlush(wrapOutboundOut(.head(.init(version: .http1_1, status: .ok))), promise: nil)
            }
            let channel = context.channel
            channel.setOption(ChannelOptions.autoRead, value: false).whenSuccess {
                channel.eventLoop.scheduleTask(in: .seconds(1)) {
                    channel.setOption(ChannelOptions.autoRead, value: true).whenSuccess { channel.read() }
                }
            }
            return
        }
        if request.uri == "/stalled" || request.uri == "/events" {
            let events = request.uri == "/events"
            let fields = NIOHTTP1.HTTPHeaders([("content-type", events ? "text/event-stream" : "application/octet-stream")])
            context.writeAndFlush(wrapOutboundOut(.head(.init(version: .http1_1, status: .ok, headers: fields))), promise: nil)
            if events {
                let channel = context.channel
                context.eventLoop.scheduleTask(in: .seconds(1)) {
                    channel.writeAndFlush(HTTPServerResponsePart.end(nil), promise: nil)
                }
            } else {
                context.channel.closeFuture.whenComplete { _ in self.stalled.store(()) }
            }
            return
        }
        let reject = request.uri == "/reject"
        if reject { context.channel.closeFuture.whenComplete { _ in self.closed.store(()) } }
        let response = NIOHTTP1.HTTPResponseHead(version: .http1_1, status: reject ? .payloadTooLarge : .ok,
                                                headers: NIOHTTP1.HTTPHeaders([("content-length", "0")]))
        context.write(wrapOutboundOut(.head(response)), promise: nil)
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }
}
