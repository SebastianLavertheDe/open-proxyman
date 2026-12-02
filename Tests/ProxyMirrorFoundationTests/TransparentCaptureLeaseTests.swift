import Foundation
import XCTest
@testable import ProxyMirrorFoundation

final class TransparentCaptureLeaseTests: XCTestCase {
    func testRecoveryRequiresLeaseAndCanRunAgainAfterOwnerExits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let lockFile = directory.appendingPathComponent("profile.lock")
        do {
            let owner = try XCTUnwrap(TransparentCaptureLease.acquire(at: lockFile))
            try withExtendedLifetime(owner) {
                XCTAssertNil(try TransparentCaptureLease.acquire(at: lockFile))
            }
        }
        XCTAssertNotNil(try TransparentCaptureLease.acquire(at: lockFile))
    }
}
