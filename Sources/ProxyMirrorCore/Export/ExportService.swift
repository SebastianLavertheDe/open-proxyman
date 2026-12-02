import Foundation
import AppKit
import UniformTypeIdentifiers
import ProxyMirrorFoundation

/// 剪贴板助手
enum CopyPaste {
    @discardableResult
    static func copy(_ text: String, to pasteboard: NSPasteboard = .general) -> Bool {
        guard !text.isEmpty else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}

/// HAR 1.2 导出 + cURL 命令生成
enum ExportService {

    static func exportHAR(_ transactions: [Transaction]) {
        guard !transactions.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "proxymirror.har"
        panel.allowedContentTypes = [UTType(filenameExtension: "har") ?? .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let records = transactions.map(SessionRecord.init)
        SessionFile.fileQueue.async {
            do {
                try writeHAR(records, to: url)
            } catch {
                reportExportFailure(error, format: "HAR")
            }
        }
    }

    static func writeHAR(_ records: [SessionRecord], to url: URL) throws {
        let har = buildHAR(records.map { $0.transaction() })
        let data = try JSONSerialization.data(withJSONObject: har, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: url, options: .atomic)
    }

    private static func reportExportFailure(_ error: Error, format: String) {
        let message = Strings.Errors.exportServiceExportFailed(String(format), LocalizedErrorPresentation.message(for: error))
        NSLog("[ProxyMirror] %@ export failed: %@", format, error.localizedDescription)
        DispatchQueue.main.async { AppState.shared.systemProxyMessage = message }
    }

    static func buildHAR(_ transactions: [Transaction], redactSensitiveHeaders: Bool? = nil) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let entries: [[String: Any]] = transactions.map { tx in
            var entry: [String: Any] = [:]
            entry["startedDateTime"] = iso.string(from: tx.startedAt)
            entry["time"] = tx.duration * 1000
            entry["_kind"] = tx.isTunnel ? "Tunnel" : "HTTP"

            var req: [String: Any] = [:]
            req["method"] = tx.method
            req["url"] = tx.fullURL
            req["httpVersion"] = tx.requestVersion
            req["headers"] = harHeaders(tx.requestHeaders)
            if tx.requestTrailers.count > 0 { req["_trailers"] = harHeaders(tx.requestTrailers) }
            req["headersSize"] = -1
            req["bodySize"] = max(tx.requestBytes, tx.requestBody.count)
            if !tx.requestBody.isEmpty {
                let mimeType = tx.requestHeaders.value(of: "Content-Type") ?? ""
                let text = mimeType.lowercased().hasPrefix("application/grpc") ? nil : String(data: tx.requestBody, encoding: .utf8)
                var post = ["mimeType": mimeType,
                            "text": text ?? tx.requestBody.base64EncodedString()]
                if text == nil { post["_encoding"] = "base64" }
                req["postData"] = post
            }
            req["_truncated"] = tx.requestTruncated
            if !tx.requestBodyComplete { req["_proxyMirrorBodyComplete"] = false }
            let qpairs = tx.query.split(separator: "&").map { p -> [String: String] in
                let kv = p.split(separator: "=", maxSplits: 1)
                return ["name": kv.first.map(String.init) ?? "", "value": kv.count > 1 ? String(kv[1]) : ""]
            }
            req["queryString"] = qpairs
            entry["request"] = req

            var resp: [String: Any] = [:]
            resp["status"] = tx.statusCode
            resp["statusText"] = tx.statusReason
            resp["httpVersion"] = tx.responseVersion
            resp["headers"] = harHeaders(tx.responseHeaders)
            if tx.responseTrailers.count > 0 { resp["_trailers"] = harHeaders(tx.responseTrailers) }
            resp["content"] = harContent(tx)
            resp["headersSize"] = -1
            resp["bodySize"] = tx.responseTransferBytes
            if let error = tx.errorText, !error.isEmpty { resp["_error"] = error }
            if let failure = tx.failure {
                resp["_proxyMirrorFailure"] = ["code": failure.code, "arguments": failure.arguments,
                                               "diagnostic": failure.diagnostic] as [String: Any]
            }
            if tx.isSSE {
                let encoded = try? JSONEncoder().encode(SSEInspectionSnapshot(transaction: tx))
                if let encoded, let snapshot = try? JSONSerialization.jsonObject(with: encoded) {
                    resp["_proxyMirrorSSE"] = snapshot
                }
            }
            resp["_truncated"] = tx.responseTruncated
            if tx.responseBodyComplete != (resp["_error"] == nil) {
                resp["_proxyMirrorBodyComplete"] = tx.responseBodyComplete
            }
            if let original = tx.originalURL { entry["_originalURL"] = original }
            if let protocolName = tx.upstreamProtocol { entry["_upstreamProtocol"] = protocolName }
            if !tx.comment.isEmpty { entry["comment"] = tx.comment }
            entry["response"] = resp

            entry["cache"] = [String: Any]()
            let details = tx.connectionDetails?.reused == true ? nil : tx.connectionDetails
            let dns = details?.dnsMilliseconds ?? -1
            let tls = details?.tlsMilliseconds ?? -1
            let connect = details?.tcpMilliseconds.map { $0 + max(0, tls) } ?? -1
            let total = tx.duration * 1000
            let untilHeaders = tx.tHeaderAt.map { min(total, max(0, $0.timeIntervalSince(tx.startedAt) * 1000)) } ?? total
            entry["timings"] = ["dns": dns, "connect": connect, "ssl": tls, "send": 0,
                                "wait": max(0, untilHeaders - max(0, dns) - max(0, connect)),
                                "receive": max(0, total - untilHeaders)]
            return entry
        }

        let har: [String: Any] = [
            "log": [
                "version": "1.2",
                "creator": ["name": "ProxyMirror",
                            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0"],
                "entries": entries,
            ]
        ]
        return (redactSensitiveHeaders ?? AppSettings.shared.redactSensitiveHeaders) ? ExportRedaction.har(har) : har
    }

    private static func harContent(_ tx: Transaction) -> [String: Any] {
        let body = tx.responseBody
        var content: [String: Any] = ["mimeType": tx.contentType]
        let encodings = SSEBodyStream.encodings(tx.responseHeaders)
        let entity: Data
        if tx.responseBodyIsDecoded {
            content["_proxyMirrorDecoded"] = true
            entity = body
        } else if !encodings.isEmpty, !body.isEmpty || tx.responseBytes > 0 || tx.responseTruncated {
            // Preserve available wire bytes for native re-import, including partial or unsupported encodings.
            content["_proxyMirrorWireBody"] = body.base64EncodedString()
            guard !body.isEmpty, !tx.responseTruncated, tx.responseBodyComplete,
                  case .success(let decoded)? = ContentCoding.decodeIfCompressed(body, encodings: encodings) else {
                content["size"] = -1
                return content
            }
            entity = decoded.0
            content["compression"] = entity.count - body.count
        } else {
            entity = body
        }
        content["size"] = encodings.isEmpty ? max(entity.count, tx.responseBytes) : entity.count
        if !tx.contentType.lowercased().hasPrefix("application/grpc"), let text = String(data: entity, encoding: .utf8) {
            content["text"] = text
        } else {
            content["text"] = entity.base64EncodedString()
            content["encoding"] = "base64"
        }
        return content
    }

    private static func harHeaders(_ headers: HTTPHeaders) -> [[String: String]] {
        headers.pairs.map { ["name": $0.name, "value": $0.value] }
    }

    /// Snapshot mutable metadata before the background writer starts.
    @MainActor
    static func exportCSV(_ transactions: [Transaction]) {
        guard !transactions.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "proxymirror.csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        CSVExportJob.start(csvSnapshot(transactions), to: url, dateStyle: csvDateStyle())
    }

    static func writeCSV(_ transactions: [Transaction], to url: URL) throws {
        try AtomicCSVWriter.write(csvSnapshot(transactions), to: url, dateStyle: csvDateStyle())
    }

    private static func csvSnapshot(_ transactions: [Transaction]) -> [CSVExportRecord] {
        transactions.map { CSVExportRecord(method: $0.method, status: $0.statusCode, url: $0.fullURL,
            contentType: $0.contentType, size: $0.totalSize, duration: $0.duration, startedAt: $0.startedAt) }
    }

    private static func csvDateStyle() -> AtomicCSVWriter.DateStyle {
        .init(uses24HourClock: AppSettings.shared.use24HourClock, includesDate: AppSettings.shared.showFullDate)
    }

    /// 生成可复用的 cURL 命令
    static func curlCommand(_ tx: Transaction) -> String {
        curlCommand(tx, runtime: .shared)
    }

    static func curlCommand(_ tx: Transaction, runtime: ProxyRuntimeContext) -> String {
        let request = HTTPRequest(method: tx.method, url: tx.fullURL,
            headers: tx.requestHeaders.pairs.map { ($0.name, $0.value) }, body: tx.requestBody)
        return CurlCommandGenerator.command(request, isTunnel: tx.isTunnel,
            proxyURL: runtime.appendProxyToCommands ? "http://127.0.0.1:\(runtime.listenerPort)" : nil,
            preserveOriginalHeaders: runtime.preserveOriginalHeaders,
            redactSensitiveHeaders: runtime.redactSensitiveHeaders)
    }

    private static func _escape(_ s: String) -> String {
        s.replacingOccurrences(of: "'", with: "'\\''")
    }

    static func httpieCommand(_ tx: Transaction) -> String {
        httpieCommand(tx, runtime: .shared)
    }

    static func httpieCommand(_ tx: Transaction, runtime: ProxyRuntimeContext) -> String {
        let request = ComposeService.request(from: tx)
        var args = ["http"]
        if runtime.appendProxyToCommands {
            let proxy = "http://127.0.0.1:\(runtime.listenerPort)"
            args += ["--proxy=http:'\(_escape(proxy))'", "--proxy=https:'\(_escape(proxy))'"]
        }
        args += ["'\(_escape(request.method))'", "'\(_escape(request.url))'"]
        args += ExportRedaction.commandHeaders(ExportRedaction.headers(request.headers, redact: runtime.redactSensitiveHeaders),
                                                preserveOriginal: runtime.preserveOriginalHeaders)
            .map { "'\(_escape($0.0 + ": " + $0.1))'" }
        let command = args.joined(separator: " ")
        if let body = request.body, !body.isEmpty {
            return "printf '%s' '\(body.base64EncodedString())' | base64 -d | " + command
        }
        return command
    }
}

@MainActor
enum RepeatService {
    private struct Request {
        let parsed: ComposeService.ParsedRequest
        let runtime: ProxyRuntimeContext
        let proxyPort: UInt16?
        let onResult: (Transaction) -> Void
    }

    private static let maxConcurrent = 4
    private static var active = 0
    private static var pending: [Request] = []
    private static var ready: [Request] = []

    static func resend(_ tx: Transaction, runtime: ProxyRuntimeContext, proxyPort: UInt16? = nil,
                       onResult: @escaping (Transaction) -> Void) {
        guard var request = ComposeService.replayRequest(from: tx) else { return }
        if runtime.noCacheOnRepeat {
            var fields = HTTPHeaders(request.headers)
            fields.disableRequestCaching(method: request.method)
            request.headers = fields.pairs
        }
        pending.append(Request(parsed: request, runtime: runtime, proxyPort: proxyPort, onResult: onResult))
        startPending()
    }

    private static func startPending() {
        while active < maxConcurrent {
            if ready.isEmpty {
                ready = Array(pending.reversed())
                pending.removeAll()
            }
            guard let request = ready.popLast() else { return }
            active += 1
            let task = ComposeService.execute(request.parsed, runtime: request.runtime, proxyPort: request.proxyPort) { result in
                active -= 1
                request.onResult(result)
                startPending()
            }
            if task == nil { active -= 1 }
        }
    }
}
