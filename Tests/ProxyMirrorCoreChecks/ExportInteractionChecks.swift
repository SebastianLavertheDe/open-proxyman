import Foundation
@testable import ProxyMirrorCore

@MainActor
func checkExportInteractions(_ test: CoreAssertions) throws {
    try checkAPIExports(test)
    try checkImportedTrafficMetrics(test)
    try checkHARCaptureBounds(test)
    try checkDiffSnapshots(test)
    try checkCapturedFailurePersistence(test)
    checkMCPPreferencesRuntime(test)
    let directory = try makeCheckDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let tx = Transaction()
    tx.method = "GET"
    tx.host = "example.test"
    tx.requestBody = Data("hello".utf8)
    tx.requestBodyComplete = true
    tx.requestHeaders = HTTPHeaders([("X-Empty", "")])
    let command = ExportService.curlCommand(tx)
    // Exercise the generated shell command through a replacement curl, without making network requests.
    let curl = directory.appendingPathComponent("curl")
    try "#!/bin/sh\nprintf '%s\\n' \"$@\"\n".write(to: curl, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: curl.path)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    process.environment = ["PATH": directory.path + ":/usr/bin:/bin"]
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let args = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .split(separator: "\n").map(String.init)
    process.waitUntilExit()
    test.equal(process.terminationStatus, 0, "Copied cURL command is valid shell")
    test.expect(zip(args, args.dropFirst()).contains { $0 == "-X" && $1 == "GET" },
                "Copied GET with a body retains explicit method")
    test.expect(args.contains("X-Empty;"), "Copied cURL transmits an explicitly empty header")
    test.expect(args.contains("hello"), "Copied cURL preserves body")
    let tunnel = Transaction()
    tunnel.isTunnel = true
    tunnel.host = "::1"
    tunnel.port = 8443
    test.expect(ExportService.curlCommand(tunnel).contains("'https://[::1]:8443'"),
                "Copied tunnel cURL uses a valid bracketed IPv6 authority")
    let settings = AppSettings.shared
    let previousProxy = settings.appendProxyToCommands
    let previousPreserve = settings.preserveOriginalHeaders
    defer { settings.appendProxyToCommands = previousProxy; settings.preserveOriginalHeaders = previousPreserve }
    settings.appendProxyToCommands = false
    test.expect(!ExportService.curlCommand(tunnel).contains("--proxy"), "CONNECT copies respect the proxy preference")
    settings.appendProxyToCommands = true
    test.expect(ExportService.curlCommand(tunnel).contains("--proxy"), "CONNECT copies can include the proxy")
    tx.requestHeaders.append("Content-Length", "5")
    tx.requestHeaders.append("Accept-Encoding", "gzip")
    tx.requestHeaders.append("Content-Encoding", "identity")
    settings.preserveOriginalHeaders = false
    test.expect(!ExportService.curlCommand(tx).contains("Content-Length: 5"), "Default cURL copies omit captured framing")
    settings.preserveOriginalHeaders = true
    for header in ["Content-Length: 5", "Accept-Encoding: gzip", "Content-Encoding: identity"] {
        test.expect(ExportService.curlCommand(tx).contains(header), "cURL can preserve \(header)")
        test.expect(ExportService.httpieCommand(tx).contains(header), "HTTPie can preserve \(header)")
    }

    let csv = directory.appendingPathComponent("traffic.csv")
    try ExportService.writeCSV([tx], to: csv)
    test.expect(try String(contentsOf: csv).contains("http://example.test/"), "CSV export writes selected request")
    let har = directory.appendingPathComponent("traffic.har")
    try ExportService.writeHAR([SessionRecord(tx)], to: har)
    let reopened = try SessionFile.importHAR(Data(contentsOf: har))
    test.equal(reopened.first?.requestBody, tx.requestBody, "HAR export preserves request body")
    let invalid = directory.appendingPathComponent("missing/subdirectory/export")
    do {
        try ExportService.writeCSV([tx], to: invalid)
        test.expect(false, "CSV write failure must propagate")
    } catch { test.expect(true, "CSV write failure propagates") }
    do {
        try ExportService.writeHAR([SessionRecord(tx)], to: invalid)
        test.expect(false, "HAR write failure must propagate")
    } catch { test.expect(true, "HAR write failure propagates") }
    let snapshot = SessionFile(transactions: [tx], pinnedDomains: [], selected: [tx.id])
    let library = directory.appendingPathComponent("library")
    try FileManager.default.createDirectory(at: library, withIntermediateDirectories: false)
    let saved = library.appendingPathComponent("saved.proxymirror")
    let store = TrafficStore(sourceFolderFile: library.appendingPathComponent("folders.json"), savedFile: saved)
    let isolated = AppState(launchServices: false, store: store)
    func awaitSessionWrites() -> String? {
        var finished = false
        var error: String?
        let waiting = isolated.finishSavingForQuit { result in
            error = result
            finished = true
        }
        test.expect(waiting, "Quit waits for queued explicit session saves")
        let deadline = Date().addingTimeInterval(5)
        while !finished, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
        test.expect(finished, "Session write completion releases the quit waiter")
        return error
    }
    let manual = directory.appendingPathComponent("manual.proxymirror")
    isolated.writeSession(snapshot, to: manual)
    test.expect(awaitSessionWrites() == nil, "A committed session permits quitting")
    test.equal(try SessionFile.decode(Data(contentsOf: manual)).selected, [tx.id], "Quit waiter observes the committed file")
    // A regular file cannot be used as a parent directory.
    isolated.writeSession(snapshot, to: manual.appendingPathComponent("invalid.proxymirror"))
    isolated.writeSession(snapshot, to: directory.appendingPathComponent("next.proxymirror"))
    test.expect(awaitSessionWrites() != nil, "A later success does not hide an earlier write failure from quit")

    // Keep a Saved snapshot dirty while a separate, writable manual save succeeds.
    store.add(tx)
    store.selectedIDs = [tx.id]
    try FileManager.default.removeItem(at: library)
    try Data().write(to: library)
    store.saveSelection()
    isolated.writeSession(snapshot, to: manual)
    test.expect(awaitSessionWrites() != nil, "Quit waits for the failing Saved library before capture restoration")
    try FileManager.default.removeItem(at: library)
    isolated.writeSession(snapshot, to: manual)
    test.expect(awaitSessionWrites() == nil, "Quit accepts both writes after the Saved location recovers")
    test.equal(try SavedRequestFolderArchive.load(legacy: saved).archive.unfiled.map(\.id), [tx.id],
               "Both the explicit document and the Saved library are committed before capture restoration")

    func importedForm(mime: String, parameters: [[String: String]], size: Int,
                      headers: [[String: String]] = []) throws -> Transaction {
        let req: [String: Any] = ["method": "POST", "url": "https://forms.example.test/", "bodySize": size, "headers": headers,
                                  "postData": ["mimeType": mime, "params": parameters] as [String: Any]]
        let data = try JSONSerialization.data(withJSONObject: ["log": ["entries": [["request": req, "response": ["status": 200]]]]])
        return try SessionFile.importHAR(data)[0]
    }
    let form = try importedForm(mime: "application/x-www-form-urlencoded", parameters: [
        ["name": "a b", "value": "a+b&"], ["name": "a b", "value": ""], ["name": "x", "value": "雪"]], size: -1)
    test.equal(form.replayRequestBody(), Data("a+b=a%2Bb%26&a+b=&x=%E9%9B%AA".utf8),
               "HAR form parameters reconstruct ordered, repeatable, percent-encoded UTF-8 fields")
    test.equal(form.requestHeaders.value(of: "Content-Type"), "application/x-www-form-urlencoded", "Form replay retains its MIME type")
    let encodedForm = try importedForm(mime: "application/x-www-form-urlencoded", parameters: [["name": "x", "value": "one"]],
                                      size: -1, headers: [["name": "Content-Encoding", "value": "gzip"]])
    test.expect(!encodedForm.canReplay, "A form without its original compressed wire body cannot be replayed")
    let multipart = try importedForm(mime: "multipart/form-data", parameters: [["name": "upload", "fileName": "file.bin"]], size: -1)
    test.expect(!multipart.canReplay && multipart.requestTruncated, "Missing multipart file bytes cannot be replayed as an empty POST")

}

@MainActor
private func checkHARCaptureBounds(_ test: CoreAssertions) throws {
    let tx = Transaction()
    tx.host = "capture.test"
    tx.method = "POST"
    tx.contentType = "text/plain"
    tx.requestBody = Data("req".utf8)
    tx.responseBody = Data("prefix".utf8)
    tx.requestBytes = 1024
    tx.responseBytes = 1024 * 1024
    tx.requestBodyComplete = true
    tx.responseBodyComplete = true
    tx.requestTruncated = true
    tx.responseTruncated = true

    func roundTrip(_ label: String, expectedText: String, replayable: Bool) throws {
        let har = ExportService.buildHAR([tx], redactSensitiveHeaders: false)
        let entries = (har["log"] as! [String: Any])["entries"] as! [[String: Any]]
        let response = entries[0]["response"] as! [String: Any]
        let content = response["content"] as! [String: Any]
        test.equal(content["size"] as? Int, 1024 * 1024, label + " reports the received identity entity size")
        test.equal(response["bodySize"] as? Int, 1024 * 1024, label + " reports the same wire size")
        test.equal(content["text"] as? String, expectedText, label + " exports only the retained bytes")
        let restored = try SessionFile.importHAR(JSONSerialization.data(withJSONObject: har))[0]
        test.expect(restored.responseTruncated, label + " preserves response truncation")
        test.equal(restored.requestBodyComplete, tx.requestBodyComplete, label + " preserves upload completion")
        test.equal(restored.requestTruncated, tx.requestTruncated, label + " preserves upload truncation")
        test.equal(restored.canReplay, replayable, label + " preserves replay eligibility")
    }
    try roundTrip("Partially retained body", expectedText: "prefix", replayable: false)
    tx.discardCapturedPayload()
    try roundTrip("Reclaimed body", expectedText: "", replayable: false)
    tx.requestBody = Data("full".utf8)
    tx.requestBytes = 4
    tx.requestTruncated = false
    try roundTrip("Only the response was reclaimed", expectedText: "", replayable: true)
    tx.requestBodyComplete = false
    try roundTrip("Upload still in progress", expectedText: "", replayable: false)
}
