import Darwin
import Dispatch
import Foundation
import ProxyMirrorSystemProxy
import ProxyMirrorFoundation
import SystemConfiguration

private final class Service: NSObject, NSXPCListenerDelegate {
    private struct Lease {
        var owner: UUID?
        let settings: SystemProxySettings
        let lock: Int32
    }

    private let uid: uid_t
    private let queue = DispatchQueue(label: "ProxyMirror.SystemProxyService")
    private var lease: Lease?
    private var recoveryScheduled = false
    private var serviceMonitor: SCPreferences?
    private var enrollmentRetryScheduled = false

    init(uid: uid_t) { self.uid = uid }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // The listener also verifies the code signature of each incoming connection.
        guard connection.effectiveUserIdentifier == uid else { return false }
        let peer = Peer(service: self)
        connection.exportedInterface = SystemProxyService.interface()
        connection.exportedObject = peer
        connection.invalidationHandler = { [weak self] in self?.disconnected(peer) }
        connection.resume()
        return true
    }

    func enable(_ port: Int, bypassHosts: [String]?, captureLocalRequests: Bool,
                for peer: Peer, reply: @escaping (String?) -> Void) {
        queue.async {
            do {
                guard let port = UInt16(exactly: port), port >= 1024 else {
                    throw SystemProxyError(.invalidPort)
                }
                guard !peer.closed, self.lease == nil else {
                    throw SystemProxyError(.busy)
                }
                let lock = try SystemProxyService.acquireLock()
                // Never take a new snapshot over a previous, un-restored takeover.
                let pending: SystemProxySettings?
                do {
                    pending = try SystemProxySettings.pendingRestore(at: SystemProxyService.journal)
                } catch {
                    Darwin.close(lock)
                    throw error
                }
                if let pending {
                    do {
                        try pending.restore()
                    } catch {
                        self.lease = Lease(owner: nil, settings: pending, lock: lock)
                        self.scheduleRecovery()
                        throw error
                    }
                }
                if let bypassHosts, let issue = SystemProxyBypassList.validationFailure(bypassHosts) {
                    Darwin.close(lock)
                    throw issue
                }
                try self.enable(port, bypassHosts: bypassHosts, captureLocalRequests: captureLocalRequests,
                                owner: peer.id, holding: lock)
                reply(nil)
            } catch {
                reply(SystemProxyError.wireValue(for: error))
            }
        }
    }

    private func enable(_ port: UInt16, bypassHosts: [String]?, captureLocalRequests: Bool,
                        owner: UUID, holding lock: Int32) throws {
        let settings = SystemProxySettings(port: port, journal: SystemProxyService.journal,
                                           bypassHosts: bypassHosts, captureLocalRequests: captureLocalRequests)
        lease = Lease(owner: owner, settings: settings, lock: lock)
        do {
            try monitorServices()
            try settings.enable()
        } catch {
            lease?.owner = nil
            if restoreLease() != nil { scheduleRecovery() }
            throw error
        }
    }

    private func monitorServices() throws {
        guard let preferences = SCPreferencesCreate(nil, "ProxyMirror network services" as CFString, nil) else {
            throw SystemProxyError(String(cString: SCErrorString(SCError())))
        }
        var context = SCPreferencesContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        guard SCPreferencesSetCallback(preferences, { _, _, info in
            guard let info else { return }
            Unmanaged<Service>.fromOpaque(info).takeUnretainedValue().enrollNewServices()
        }, &context), SCPreferencesSetDispatchQueue(preferences, queue) else {
            throw SystemProxyError(String(cString: SCErrorString(SCError())))
        }
        serviceMonitor = preferences
    }

    private func enrollNewServices() {
        guard let lease, lease.owner != nil else { return }
        do {
            try lease.settings.enrollNewServices()
        } catch {
            guard !enrollmentRetryScheduled else { return }
            NSLog("[ProxyMirror] 新网络服务接管等待重试：%@", error.localizedDescription)
            enrollmentRetryScheduled = true
            queue.asyncAfter(deadline: .now() + .seconds(2)) {
                self.enrollmentRetryScheduled = false
                self.enrollNewServices()
            }
        }
    }

    func restore(for peer: Peer, previousConfiguration: Bool = true, reply: @escaping (String?) -> Void) {
        queue.async {
            guard let lease = self.lease else { reply(nil); return }
            guard lease.owner == peer.id else { reply(SystemProxyError(.notOwner).wireValue); return }
            reply(self.restoreLease(previousConfiguration: previousConfiguration))
        }
    }

    func updateBypass(_ hosts: [String]?, captureLocalRequests: Bool,
                      for peer: Peer, reply: @escaping (String?) -> Void) {
        queue.async {
            guard let lease = self.lease, lease.owner == peer.id, !peer.closed else {
                reply(SystemProxyError(.notOwner).wireValue); return
            }
            do {
                try lease.settings.updateBypass(hosts, captureLocalRequests: captureLocalRequests)
                reply(nil)
            } catch {
                reply(SystemProxyError.wireValue(for: error))
            }
        }
    }

    private func disconnected(_ peer: Peer) {
        queue.async {
            peer.closed = true
            guard self.lease?.owner == peer.id else { return }
            self.lease?.owner = nil
            self.recoverIfNeeded()
        }
    }

    // Serialized with takeover and normal restoration.
    private func restoreLease(previousConfiguration: Bool = true) -> String? {
        guard let lease else { return nil }
        do {
            try lease.settings.restore(previousConfiguration: previousConfiguration)
            if let monitor = serviceMonitor {
                SCPreferencesSetDispatchQueue(monitor, nil)
                serviceMonitor = nil
            }
            Darwin.close(lease.lock)
            self.lease = nil
            return nil
        } catch {
            return SystemProxyError.wireValue(for: error)
        }
    }

    func recoverOnLaunch() {
        queue.async { self.recoverIfNeeded() }
    }

    private func recoverIfNeeded() {
        guard lease?.owner == nil else { return }
        if lease == nil, FileManager.default.fileExists(atPath: SystemProxyService.journal.path) {
            do {
                let lock = try SystemProxyService.acquireLock()
                do {
                    if let pending = try SystemProxySettings.pendingRestore(at: SystemProxyService.journal) {
                        lease = Lease(owner: nil, settings: pending, lock: lock)
                    } else {
                        Darwin.close(lock)
                    }
                } catch {
                    Darwin.close(lock)
                    throw error
                }
            } catch {
                NSLog("[ProxyMirror] 系统代理恢复等待重试：%@", error.localizedDescription)
                scheduleRecovery()
                return
            }
        }
        if let message = restoreLease() {
            NSLog("[ProxyMirror] 系统代理恢复等待重试：%@", message)
            scheduleRecovery()
        }
    }

    private func scheduleRecovery() {
        guard !recoveryScheduled else { return }
        recoveryScheduled = true
        queue.asyncAfter(deadline: .now() + .seconds(2)) {
            self.recoveryScheduled = false
            self.recoverIfNeeded()
        }
    }

    func terminate() {
        queue.async {
            for attempt in 0..<3 {
                if self.restoreLease() == nil { exit(EXIT_SUCCESS) }
                if attempt < 2 { sleep(1) }
            }
            // Leave the journal so launchd or the next installer can recover the settings.
            exit(EXIT_FAILURE)
        }
    }
}

private final class Peer: NSObject, SystemProxyServiceProtocol {
    let id = UUID()
    var closed = false // Accessed only on the service queue.
    private let service: Service

    init(service: Service) { self.service = service }

    func enable(_ port: Int, hosts: [String]?, captureLocalRequests: Bool, reply: @escaping (String?) -> Void) {
        service.enable(port, bypassHosts: hosts, captureLocalRequests: captureLocalRequests, for: self, reply: reply)
    }

    func updateBypass(_ hosts: [String]?, captureLocalRequests: Bool, reply: @escaping (String?) -> Void) {
        service.updateBypass(hosts, captureLocalRequests: captureLocalRequests, for: self, reply: reply)
    }

    func restore(reply: @escaping (String?) -> Void) {
        service.restore(for: self, reply: reply)
    }

    func disableOwned(reply: @escaping (String?) -> Void) {
        service.restore(for: self, previousConfiguration: false, reply: reply)
    }
}

private func run() throws {
    let arguments = CommandLine.arguments
    if arguments.count == 2, arguments[1] == "--version" {
        print(SystemProxyService.version)
        return
    }
    guard geteuid() == 0 else { throw SystemProxyError(.authorizationRequired) }
    // The one-time installer may start with only its effective UID elevated.
    guard getuid() == 0 || setuid(0) == 0 else {
        throw SystemProxyError(.installationFailed)
    }
    umask(0o077)
    if arguments.count >= 2, arguments[1] == "--install-ca" {
        guard let plan = CertificateTrustInstallPlan(helperArguments: Array(arguments.dropFirst())) else {
            throw SystemProxyError(.invalidArguments)
        }
        try Installer.installCertificate(plan)
        return
    }
    if arguments.count == 2, arguments[1] == "--uninstall" {
        try Installer.uninstall()
        return
    }
    guard arguments.count == 4, let uid = uid_t(arguments[2]), uid > 0,
          SystemProxyService.isValidHash(arguments[3]) else {
        throw SystemProxyError(.invalidArguments)
    }
    let hash = arguments[3]
    switch arguments[1] {
    case "--install":
        try Installer.install(from: URL(fileURLWithPath: arguments[0]), uid: uid, appHash: hash)
    case "--serve":
        let service = Service(uid: uid)
        let listener = NSXPCListener(machServiceName: SystemProxyService.name)
        listener.setConnectionCodeSigningRequirement(
            SystemProxyService.requirement(identifier: SystemProxyService.appIdentifier, hash: hash))
        listener.delegate = service
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        termination.setEventHandler { service.terminate() }
        termination.resume()
        service.recoverOnLaunch()
        listener.resume()
        withExtendedLifetime((listener, termination)) { dispatchMain() }
    default:
        throw SystemProxyError(.invalidArguments)
    }
}

do {
    try run()
} catch {
    let message = SystemProxyError.wireValue(for: error) + "\n"
    FileHandle.standardError.write(Data(message.utf8))
    exit(EXIT_FAILURE)
}
