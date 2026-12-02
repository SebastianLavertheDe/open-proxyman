import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Serializes Network Extension profile changes between instances. The OS releases the lock on exit.
package final class TransparentCaptureLease {
    private let descriptor: Int32

    private init(descriptor: Int32) { self.descriptor = descriptor }

    package static func acquire(at url: URL) throws -> TransparentCaptureLease? {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return TransparentCaptureLease(descriptor: descriptor)
    }

    deinit { close(descriptor) }
}
