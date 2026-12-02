import Foundation
@testable import ProxyMirrorCore

@MainActor
func checkImportedTrafficMetrics(_ test: CoreAssertions) throws {
    func har(_ request: Int, _ response: Int, time: Double = 0) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["log": ["entries": [[
            "time": time,
            "request": ["method": "GET", "url": "https://metrics.example.test/", "bodySize": request] as [String: Any],
            "response": ["status": 200, "bodySize": response,
                         "content": ["text": "ok", "mimeType": "text/plain"]] as [String: Any],
        ]]]])
    }
    test.rejects(try SessionFile.importHAR(har(Int.max, Int.max)), with: SessionFile.SessionError.self,
                 "HAR rejects an overflowing aggregate without creating a displayable transaction")
    test.rejects(try SessionFile.importHAR(har(-2, 0)), with: SessionFile.SessionError.self,
                 "HAR rejects negative counters other than its unknown-length sentinel")
    test.rejects(try SessionFile.importHAR(har(0, 0, time: Double.greatestFiniteMagnitude)), with: SessionFile.SessionError.self,
                 "HAR rejects durations that cannot be safely converted for display")
    let ordinary = try SessionFile.importHAR(har(-1, 0)).first!
    test.equal(ordinary.requestBytes, 0, "Unknown HAR request length uses the captured bytes")
    test.equal(ordinary.responseBytes, 2, "Underreported HAR response length cannot hide captured bytes")

    let tx = Transaction()
    tx.host = "metrics.example.test"
    let session = SessionFile(transactions: [tx], pinnedDomains: [], selected: [])
    var document = try JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as! [String: Any]
    var records = document["records"] as! [[String: Any]]
    records[0]["requestBytes"] = Int.max; records[0]["responseBytes"] = Int.max
    document["records"] = records
    let invalid = try JSONSerialization.data(withJSONObject: document)
    test.rejects(try SessionFile.decode(invalid), with: SessionFile.SessionError.self,
                 "Native sessions reject the same invalid counter aggregate")

    tx.requestBytes = Int.max; tx.responseBytes = Int.max
    test.equal(tx.totalSize, Int.max, "Defensive transaction totals saturate for explicitly constructed records")
    let directory = try makeCheckDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let csv = directory.appendingPathComponent("metrics.csv")
    try ExportService.writeCSV([tx], to: csv)
    test.expect(try String(contentsOf: csv).contains(String(Int.max)), "CSV writes a bounded total instead of trapping")

    let externalData = try JSONSerialization.data(withJSONObject: ["log": ["entries": [[
        "request": ["method": "GET", "url": "https://metrics.example.test/compressed"],
        "response": ["status": 200, "bodySize": 35, "headers": [["name": "Content-Encoding", "value": "gzip"]],
                     "content": ["size": 2048, "text": String(repeating: "x", count: 2048), "mimeType": "text/plain"]] as [String: Any],
    ]]]])
    let external = try SessionFile.importHAR(externalData)[0]
    test.equal(external.responseBody.count, 2048, "Imported entity retains every decoded byte for inspection")
    test.equal(external.responseTransferBytes, 35, "Imported response byte count comes from the wire")
    test.equal(external.totalSize, 35, "CSV and total sizes retain the compressed transfer count")
    test.equal(TrafficColumn.response.sortKey(external), "35", "List response size sorts by wire bytes")
    test.equal(FlowSummarySample(external).downloadedBytes, 35, "Summary uses the same transfer count")
    let store = TrafficStore(sourceFolderFile: directory.appendingPathComponent("folders.json"),
                             savedFile: directory.appendingPathComponent("saved.proxymirror"))
    let app = AppState(launchServices: false, store: store)
    store.loadArchive([external], name: "HAR", selection: [external.id])
    let query = try AutomationControl.execute(["operation": "query_flows", "selected": true], app: app)
    let row = (try JSONSerialization.jsonObject(with: query) as! [[String: Any]])[0]
    test.equal(row["responseBytes"] as? Int, 35, "Automation flow queries report compressed transfer size")
    let native = try SessionFile.decode(NativeLogExport.data(["selected": true], app: app)).records[0]
    test.equal(native.responseBytes, 35, "Native log snapshots preserve wire bytes")
    test.equal(try native.validatedMetrics().responseBytes, 35, "Native validation does not inflate a known wire count")
    try ExportService.writeCSV([external], to: csv)
    test.expect(try String(contentsOf: csv).contains(",\"35\","), "Desktop CSV writes the transferred bytes")
    let automatedCSV = try AutomationControl.execute(["operation": "export_flows", "selected": true, "format": "csv"], app: app)
    let responseColumn = String(decoding: automatedCSV, as: UTF8.self).components(separatedBy: "\r\n")[1].split(separator: ",").last
    test.equal(responseColumn.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }, "35",
               "Automation CSV shares the wire count")
}
