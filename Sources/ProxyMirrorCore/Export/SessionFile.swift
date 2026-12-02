import Foundation
import AppKit
import UniformTypeIdentifiers
import ProxyMirrorFoundation

struct SessionRecord: Codable, Sendable {
    let id: UUID
    let startedAt: Date
    let seq: Int
    let state: TxState
    let method: String
    let scheme: String
    let host: String
    let port: Int
    let path: String
    let query: String
    let statusCode: Int
    let statusReason: String
    let errorText: String?
    let failure: CapturedFailure?
    let suspectedPinning: Bool?
    let responseBodyIsDecoded: Bool?
    let isTLSIntercepted: Bool
    let isTunnel: Bool
    let isWebSocket: Bool
    let websocketFrames: [WSFrame]?
    let hidden: Bool?
    let requestHeaders: HTTPHeaders
    let responseHeaders: HTTPHeaders
    let requestBody: Data
    let responseBody: Data
    let requestBytes: Int
    let responseBytes: Int
    let requestVersion: String
    let responseVersion: String
    let upstreamProtocol: String?
    let connectionDetails: ProxyConnectionDetails?
    let originalURL: String?
    let resolvedAddress: String?
    let isTransparent: Bool?
    let simulatedLatencyMs: Int?
    let requestTrailers: HTTPHeaders
    let responseTrailers: HTTPHeaders
    let requestBodyComplete: Bool
    let responseBodyComplete: Bool
    let requestTruncated: Bool
    let responseTruncated: Bool
    let contentType: String
    let duration: TimeInterval
    let comment: String
    let isFlagged: Bool
    let highlightName: String?
    let strikethrough: Bool
    let matchedByMapLocal: Bool
    let matchedByMapRemote: Bool
    let matchedByBlock: Bool
    let breakpointRules: [String]?
    let scriptingLogs: [String]?
    let clientName: String?
    let clientPID: Int32?
    let clientBundle: String?
    let isIOSSimulator: Bool?
    let clientAddress: String?
    let tConnected: Date?
    let tHeaderAt: Date?
    let sse: SSEInspectionSnapshot?

    init(_ tx: Transaction) {
        id = tx.id
        startedAt = tx.startedAt
        seq = tx.seq
        state = tx.state
        method = tx.method
        scheme = tx.scheme
        host = tx.host
        port = tx.port
        path = tx.path
        query = tx.query
        statusCode = tx.statusCode
        statusReason = tx.statusReason
        errorText = tx.errorText
        failure = tx.failure
        suspectedPinning = tx.suspectedPinning ? true : nil
        responseBodyIsDecoded = tx.responseBodyIsDecoded ? true : nil
        isTLSIntercepted = tx.isTLSIntercepted
        isTunnel = tx.isTunnel
        isWebSocket = tx.isWebSocket
        let payload = tx.capturedPayloadSnapshot()
        websocketFrames = payload.frames.isEmpty ? nil : payload.frames
        hidden = tx.hideFromList ? true : nil
        requestHeaders = tx.requestHeaders
        responseHeaders = tx.responseHeaders
        requestBody = payload.request
        responseBody = payload.response
        requestBytes = payload.requestBytes
        responseBytes = payload.responseBytes
        requestVersion = tx.requestVersion
        responseVersion = tx.responseVersion
        upstreamProtocol = tx.upstreamProtocol
        connectionDetails = tx.connectionDetails
        originalURL = tx.originalURL
        resolvedAddress = tx.resolvedAddress
        isTransparent = tx.isTransparent ? true : nil
        simulatedLatencyMs = tx.simulatedLatencyMs
        requestTrailers = tx.requestTrailers
        responseTrailers = tx.responseTrailers
        requestBodyComplete = tx.requestBodyComplete
        responseBodyComplete = tx.responseBodyComplete
        requestTruncated = payload.requestTruncated
        responseTruncated = payload.responseTruncated
        contentType = tx.contentType
        duration = tx.duration
        comment = tx.comment
        isFlagged = tx.isFlagged
        highlightName = tx.highlightName
        strikethrough = tx.strikethrough
        matchedByMapLocal = tx.matchedByMapLocal
        matchedByMapRemote = tx.matchedByMapRemote
        matchedByBlock = tx.matchedByBlock
        breakpointRules = tx.breakpointRules.isEmpty ? nil : tx.breakpointRules
        scriptingLogs = tx.scriptingLogs.isEmpty ? nil : tx.scriptingLogs
        clientName = tx.clientName
        clientPID = tx.clientPID
        clientBundle = tx.clientBundle
        isIOSSimulator = tx.isIOSSimulator ? true : nil
        clientAddress = tx.clientAddress
        tConnected = tx.tConnected
        tHeaderAt = tx.tHeaderAt
        sse = tx.isSSE ? SSEInspectionSnapshot(transaction: tx) : nil
    }

    func transaction() -> Transaction {
        let tx = Transaction(id: id, startedAt: startedAt)
        tx.seq = seq
        tx.state = state
        tx.method = method
        tx.scheme = scheme
        tx.host = host
        tx.port = port
        tx.path = path
        tx.query = query
        tx.statusCode = statusCode
        tx.statusReason = statusReason
        tx.errorText = errorText
        if let failure { tx.setFailure(failure) }
        tx.suspectedPinning = suspectedPinning ?? false
        tx.responseBodyIsDecoded = responseBodyIsDecoded ?? false
        tx.isTLSIntercepted = isTLSIntercepted
        tx.isTunnel = isTunnel
        tx.isWebSocket = isWebSocket
        tx.websocketFrames = websocketFrames ?? []
        tx.hideFromList = hidden == true
        tx.requestHeaders = requestHeaders
        tx.responseHeaders = responseHeaders
        tx.requestBody = requestBody
        tx.responseBody = responseBody
        tx.requestBytes = requestBytes
        tx.responseBytes = responseBytes
        tx.requestVersion = requestVersion
        tx.responseVersion = responseVersion
        tx.upstreamProtocol = upstreamProtocol
        tx.connectionDetails = connectionDetails
        tx.originalURL = originalURL
        tx.resolvedAddress = resolvedAddress
        tx.isTransparent = isTransparent ?? false
        tx.simulatedLatencyMs = simulatedLatencyMs
        tx.requestTrailers = requestTrailers
        tx.responseTrailers = responseTrailers
        tx.requestBodyComplete = requestBodyComplete
        tx.responseBodyComplete = responseBodyComplete
        tx.requestTruncated = requestTruncated
        tx.responseTruncated = responseTruncated
        tx.contentType = contentType
        tx.duration = duration
        tx.comment = comment
        tx.isFlagged = isFlagged
        tx.highlightName = highlightName
        tx.strikethrough = strikethrough
        tx.matchedByMapLocal = matchedByMapLocal
        tx.matchedByMapRemote = matchedByMapRemote
        tx.matchedByBlock = matchedByBlock
        tx.breakpointRules = breakpointRules ?? []
        tx.scriptingLogs = scriptingLogs ?? []
        tx.clientName = clientName
        tx.clientPID = clientPID
        tx.clientBundle = clientBundle
        tx.isIOSSimulator = isIOSSimulator ?? false
        tx.clientAddress = clientAddress
        tx.tConnected = tConnected
        tx.tHeaderAt = tHeaderAt
        if let sse { tx.applySSESnapshot(sse) }
        else if tx.isSSE { tx.restoreSSEFromBody() }
        return tx
    }

    func validatedMetrics() throws -> ImportedTrafficMetrics {
        try ImportedTrafficMetrics(requestBytes: requestBytes, responseBytes: responseBytes,
                                   capturedRequest: requestBody.count, capturedResponse: responseBodyIsDecoded == true ? 0 : responseBody.count,
                                   durationSeconds: duration)
    }
}

struct SessionFile: Codable, Sendable {
    enum SessionError: LocalizedError, OperationIssueProviding {
        case unsupportedVersion, duplicateIDs, invalidHAR, invalidMetrics

        var operationIssue: OperationIssue {
            switch self {
            case .unsupportedVersion: return OperationIssue.modelSessionUnsupportedVersion
            case .duplicateIDs: return OperationIssue.modelSessionDuplicateIds
            case .invalidHAR: return OperationIssue.modelSessionHarInvalid
            case .invalidMetrics: return OperationIssue.sessionInvalidMetrics
            }
        }
        var errorDescription: String? { operationIssue.diagnostic }
    }

    static let currentVersion = 2
    static let fileExtension = "proxymirror"
    static let fileQueue = DispatchQueue(label: "proxymirror.session-files", qos: .userInitiated)
    let version: Int
    let records: [SessionRecord]
    let pinnedDomains: [String]
    let selected: [UUID]

    init(transactions: [Transaction], pinnedDomains: [String], selected: Set<UUID>) {
        version = Self.currentVersion
        records = transactions.map(SessionRecord.init)
        self.pinnedDomains = pinnedDomains
        self.selected = records.map(\.id).filter(selected.contains)
    }

    static func decode(_ data: Data) throws -> SessionFile {
        let decoder = JSONDecoder()
        let header = try decoder.decode(ImportHeader.self, from: data)
        if header.format == "proxymirror-domain-logs" {
            let bundle = try decoder.decode(DomainLogs.self, from: data)
            guard bundle.version == 1 else { throw SessionError.unsupportedVersion }
            var records: [SessionRecord] = bundle.sessions.flatMap { $0.session.records }
            records.sort { (left: SessionRecord, right: SessionRecord) -> Bool in
                if left.startedAt == right.startedAt { return left.seq < right.seq }
                return left.startedAt < right.startedAt
            }
            let recordIDs: [UUID] = records.map { $0.id }
            guard Set(recordIDs).count == records.count else { throw SessionError.duplicateIDs }
            var pins = Set<String>(), selection = Set<UUID>()
            let pinnedDomains = bundle.sessions.flatMap { $0.session.pinnedDomains }.filter { pins.insert($0).inserted }
            for group in bundle.sessions { selection.formUnion(group.session.selected) }
            let selectedIDs: [UUID] = recordIDs.filter { selection.contains($0) }
            return Self(records: records, pinnedDomains: pinnedDomains, selected: selectedIDs)
        }
        return try decoder.decode(Self.self, from: data)
    }

    private struct ImportHeader: Decodable { let format: String? }
    private struct DomainLogs: Decodable {
        struct Group: Decodable { let domain: String; let session: SessionFile }
        let version: Int
        let sessions: [Group]
    }

    private init(records: [SessionRecord], pinnedDomains: [String], selected: [UUID]) {
        version = Self.currentVersion; self.records = records; self.pinnedDomains = pinnedDomains; self.selected = selected
    }

    private enum CodingKeys: String, CodingKey { case version, records, pinnedDomains, selected }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else { throw SessionError.unsupportedVersion }
        records = try fields.decode([SessionRecord].self, forKey: .records)
        guard Set(records.map(\.id)).count == records.count else { throw SessionError.duplicateIDs }
        for record in records {
            do { _ = try record.validatedMetrics() }
            catch { throw SessionError.invalidMetrics }
        }
        pinnedDomains = try fields.decode([String].self, forKey: .pinnedDomains)
        selected = try fields.decode([UUID].self, forKey: .selected)
    }

    @MainActor
    func save() throws {
        if let url = Self.selectSaveFile() { try write(to: url, redactSensitiveHeaders: AppSettings.shared.redactSensitiveHeaders) }
    }

    func exportData(redactSensitiveHeaders: Bool = false) throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard redactSensitiveHeaders,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return data }
        return try JSONSerialization.data(withJSONObject: ExportRedaction.har(object))
    }

    func write(to url: URL, redactSensitiveHeaders: Bool = false) throws {
        try PrivateAppFile.write(exportData(redactSensitiveHeaders: redactSensitiveHeaders), to: url)
    }

    @MainActor
    static func selectSaveFile() -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Session.\(Self.fileExtension)"
        if let type = UTType(filenameExtension: Self.fileExtension) { panel.allowedContentTypes = [type] }
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor
    static func selectFile(extensions: [String] = [fileExtension, "har", "xml", "chlsx", "chlsj", "chls", "chlz"] + SessionImportCompatibility.proxymanExtensions) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    static func importHAR(_ data: Data) throws -> [Transaction] {
        let har = try JSONDecoder().decode(HARFile.self, from: data)
        let iso = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return try har.log.entries.enumerated().map { index, entry in
            guard let target = URLParser.parse(target: entry.request.url), let host = target.host,
                  let scheme = target.scheme else { throw SessionError.invalidHAR }
            let date = entry.startedDateTime.flatMap { fractional.date(from: $0) ?? iso.date(from: $0) }
            let tx = Transaction(startedAt: date ?? Date())
            tx.seq = index + 1
            tx.method = entry.request.method
            tx.scheme = scheme
            tx.host = host
            tx.port = target.port
            (tx.path, tx.query) = splitQueryPath(target.path)
            tx.originalURL = entry._originalURL
            tx.requestHeaders = entry.request.headers ?? HTTPHeaders()
            tx.responseHeaders = entry.response.headers ?? HTTPHeaders()
            tx.requestTrailers = entry.request._trailers ?? HTTPHeaders()
            tx.responseTrailers = entry.response._trailers ?? HTTPHeaders()
            tx.requestVersion = entry.request.httpVersion ?? ""
            tx.responseVersion = entry.response.httpVersion ?? ""
            tx.upstreamProtocol = entry._upstreamProtocol
            let post = entry.request.postData
            let requestBody = try post?.requestBytes(headers: tx.requestHeaders)
            tx.requestBody = requestBody ?? Data()
            if let mime = post?.mimeType, !tx.requestHeaders.contains("Content-Type") {
                tx.requestHeaders.append("Content-Type", mime)
            }
            let content = entry.response.content
            let wireBody = content?._proxyMirrorWireBody
            if let wireBody {
                guard let bytes = Data(base64Encoded: wireBody) else { throw SessionError.invalidHAR }
                tx.responseBody = bytes
            } else {
                tx.responseBody = try content?.bytes() ?? Data()
                // Previous ProxyMirror HARs put encoded wire bytes directly in content.text.
                tx.responseBodyIsDecoded = !SSEBodyStream.encodings(tx.responseHeaders).isEmpty
                    && (content?._proxyMirrorDecoded == true || har.log.creator?.name != "ProxyMirror")
            }
            // Decoded entity bytes cannot be a lower bound for a known compressed transfer size.
            let knownEncodedSize = tx.responseBodyIsDecoded && entry.response.bodySize.map { $0 >= 0 } == true
            let metrics: ImportedTrafficMetrics
            do {
                metrics = try .har(requestBytes: entry.request.bodySize, responseBytes: entry.response.bodySize,
                                   capturedRequest: tx.requestBody.count, capturedResponse: knownEncodedSize ? 0 : tx.responseBody.count,
                                   milliseconds: entry.time)
            } catch { throw SessionError.invalidHAR }
            tx.requestBytes = metrics.requestBytes
            tx.responseBytes = metrics.responseBytes
            let requestAvailable = post == nil || requestBody != nil
            tx.requestBodyComplete = entry.request._proxyMirrorBodyComplete != false && requestAvailable
            let error = entry.response._error.flatMap { $0.isEmpty ? nil : $0 }
            tx.responseBodyComplete = entry.response._proxyMirrorBodyComplete ?? (error == nil)
            let reconstructedForm = post?.params != nil && post?.text == nil && requestBody != nil
            tx.requestTruncated = entry.request._truncated == true || !requestAvailable
                || (!reconstructedForm && tx.requestBody.count < tx.requestBytes)
            let expectedEntitySize = tx.responseBodyIsDecoded ? content?.size : tx.responseBytes
            tx.responseTruncated = entry.response._truncated == true
                || expectedEntitySize.map { tx.responseBody.count < $0 } == true
                || (tx.responseBodyIsDecoded && content?.text == nil && tx.responseBytes > 0)
            tx.statusCode = entry.response.status
            tx.statusReason = entry.response.statusText ?? ""
            tx.errorText = error
            if let failure = entry.response._proxyMirrorFailure { tx.setFailure(failure) }
            tx.state = tx.errorText == nil && tx.statusCode > 0 ? .completed : .failed
            tx.isTunnel = tx.method == "CONNECT"
            tx.isWebSocket = tx.statusCode == 101
            tx.contentType = entry.response.content?.mimeType ?? tx.responseHeaders.value(of: "Content-Type") ?? ""
            tx.duration = metrics.durationSeconds
            tx.comment = entry.comment ?? ""
            if let snapshot = entry.response._proxyMirrorSSE,
               !snapshot.events.isEmpty || snapshot.truncated || snapshot.issue != nil || snapshot.deferred {
                tx.applySSESnapshot(snapshot)
            } else if tx.isSSE {
                tx.restoreSSEFromBody()
            }
            return tx
        }
    }
}

private struct HARFile: Decodable {
    struct Log: Decodable {
        struct Creator: Decodable { let name: String? }
        let creator: Creator?
        let entries: [Entry]
    }
    struct Entry: Decodable {
        let startedDateTime: String?
        let time: Double?
        let request: Request
        let response: Response
        let comment: String?
        let _originalURL: String?
        let _upstreamProtocol: String?
    }
    struct Request: Decodable {
        let url: String
        let method: String
        let headers: HTTPHeaders?
        let httpVersion: String?
        let bodySize: Int?
        let postData: Content?
        let _truncated: Bool?
        let _proxyMirrorBodyComplete: Bool?
        let _trailers: HTTPHeaders?
    }
    struct Response: Decodable {
        let status: Int
        let statusText: String?
        let headers: HTTPHeaders?
        let httpVersion: String?
        let bodySize: Int?
        let content: Content?
        let _error: String?
        let _proxyMirrorFailure: CapturedFailure?
        let _proxyMirrorSSE: SSEInspectionSnapshot?
        let _truncated: Bool?
        let _proxyMirrorBodyComplete: Bool?
        let _trailers: HTTPHeaders?
    }
    struct Content: Decodable {
        let mimeType: String?
        let text: String?
        let encoding: String?
        let _encoding: String?
        let _proxyMirrorWireBody: String?
        let _proxyMirrorDecoded: Bool?
        let size: Int?
        let params: [Parameter]?

        struct Parameter: Decodable {
            let name: String
            let value: String?
            let fileName: String?
        }

        func requestBytes(headers: HTTPHeaders) throws -> Data? {
            if text != nil { return try bytes() }
            guard let params, SSEBodyStream.encodings(headers).isEmpty,
                  mimeType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased()
                    == "application/x-www-form-urlencoded",
                  params.allSatisfy({ $0.fileName == nil && $0.value != nil }) else { return nil }
            func encode(_ text: String) -> String {
                var output = ""
                for byte in text.utf8 {
                    switch byte {
                    case 48...57, 65...90, 97...122, 42, 45, 46, 95: output.append(Character(UnicodeScalar(byte)))
                    case 32: output.append("+")
                    default: output += String(format: "%%%02X", byte)
                    }
                }
                return output
            }
            return Data(params.map { encode($0.name) + "=" + encode($0.value ?? "") }.joined(separator: "&").utf8)
        }

        func bytes() throws -> Data {
            guard let text else { return Data() }
            if (encoding ?? _encoding) == "base64" {
                guard let data = Data(base64Encoded: text) else { throw SessionFile.SessionError.invalidHAR }
                return data
            }
            return Data(text.utf8)
        }
    }
    let log: Log
}
