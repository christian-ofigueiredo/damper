import Foundation
import ServiceManagement

public enum HelperServiceStatus: String, Sendable, Codable {
    case notRegistered = "not_registered"
    case enabled = "enabled"
    case requiresApproval = "requires_approval"
    case notFound = "not_found"

    public var label: String {
        switch self {
        case .notRegistered: return "Off"
        case .enabled: return "Active"
        case .requiresApproval: return "Needs Approval"
        case .notFound: return "Not Bundled"
        }
    }
}

/// Manages registration of the optional `SMAppService.daemon` privileged helper and performs
/// authenticated XPC sampling for root/system UIDs (converting raw counters to real CPU% & wakeups/s).
public final class DamperHelperClient: @unchecked Sendable {
    private struct PrevRaw {
        let userTimeNs: UInt64
        let sysTimeNs: UInt64
        let pkgIdleWakeups: UInt64
        let interruptWakeups: UInt64
        let diskReadBytes: UInt64
        let diskWriteBytes: UInt64
        let startAbstime: UInt64
    }

    private let lock = NSLock()
    private var connection: NSXPCConnection?
    private var previousByPID: [pid_t: PrevRaw] = [:]
    private var previousTimestampNs: UInt64 = 0
    private var cliProbeDone: Bool = false
    private var cliHelperReachable: Bool = false

    public static var isRunningInsideAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public init() {}

    deinit {
        invalidateConnection()
    }

    public static func serviceStatus() -> HelperServiceStatus {
        resolve(SMAppService.daemon(plistName: DamperHelperConstants.plistName).status,
                helperBundled: isHelperBundled(in: Bundle.main.bundleURL))
    }

    /// macOS answers `.notFound` both when the app carries no helper and when the helper was never
    /// turned on, so the app's own files decide which of the two it is.
    static func resolve(_ status: SMAppService.Status, helperBundled: Bool) -> HelperServiceStatus {
        switch status {
        case .notRegistered: return .notRegistered
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notFound: return helperBundled ? .notRegistered : .notFound
        @unknown default: return .notRegistered
        }
    }

    /// Whether the app at `appURL` carries the helper: its launchd plist and the program it names.
    static func isHelperBundled(in appURL: URL) -> Bool {
        let plist = appURL.appendingPathComponent("Contents/Library/LaunchDaemons/\(DamperHelperConstants.plistName)")
        guard let data = try? Data(contentsOf: plist),
              let job = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let program = job["BundleProgram"] as? String else { return false }
        return FileManager.default.isExecutableFile(atPath: appURL.appendingPathComponent(program).path)
    }

    public static func register() throws -> HelperServiceStatus {
        let svc = SMAppService.daemon(plistName: DamperHelperConstants.plistName)
        try svc.register()
        return serviceStatus()
    }

    public static func unregister() throws -> HelperServiceStatus {
        let svc = SMAppService.daemon(plistName: DamperHelperConstants.plistName)
        try svc.unregister()
        return serviceStatus()
    }

    public static func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public func invalidateConnection() {
        lock.lock()
        let conn = connection
        connection = nil
        lock.unlock()
        conn?.invalidate()
    }

    private func getOrCreateConnection() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let existing = connection { return existing }

        let conn = NSXPCConnection(machServiceName: DamperHelperConstants.machServiceName, options: .privileged)
        conn.remoteObjectInterface = NSXPCInterface(with: DamperHelperXPCProtocol.self)
        conn.invalidationHandler = { [weak self] in
            self?.lock.lock()
            self?.connection = nil
            self?.lock.unlock()
        }
        conn.resume()
        connection = conn
        return conn
    }

    /// Checks whether the privileged helper daemon is reachable and responsive.
    public func ping(timeoutSeconds: Double = 0.5) -> (version: String, pid: pid_t)? {
        if Self.isRunningInsideAppBundle && Self.serviceStatus() != .enabled {
            return nil
        }
        let conn = getOrCreateConnection()
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var value: (String, pid_t)? }
        let box = Box()

        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in sem.signal() }) as? DamperHelperXPCProtocol else {
            return nil
        }
        proxy.ping { ver, pid in
            box.value = (ver, pid)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + timeoutSeconds)
        return box.value
    }

    /// Samples all non-user UID processes natively via the privileged helper, returning real
    /// CPU%, package idle wakeups/s, interrupt wakeups/s, disk I/O, and physical footprint.
    /// Returns `nil` if the helper is not enabled or unreachable (caller falls back to `/bin/ps`).
    public func sampleSystemProcesses(
        excludingUID userUID: uid_t,
        gpuUsage: [pid_t: GPUProcessUsage],
        timeoutSeconds: Double = 1.5
    ) -> [ProcessMetrics]? {
        if Self.isRunningInsideAppBundle {
            guard Self.serviceStatus() == .enabled else { return nil }
        } else {
            lock.lock()
            let probed = cliProbeDone
            let reachable = cliHelperReachable
            lock.unlock()
            if !probed {
                let ok = (ping(timeoutSeconds: 0.25) != nil)
                lock.lock()
                cliProbeDone = true
                cliHelperReachable = ok
                lock.unlock()
                if !ok { return nil }
            } else if !reachable {
                return nil
            }
        }
        let conn = getOrCreateConnection()
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var data: Data? }
        let box = Box()

        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ _ in sem.signal() }) as? DamperHelperXPCProtocol else {
            return nil
        }

        let t0 = DispatchTime.now().uptimeNanoseconds
        proxy.sampleSystemProcesses(excludingUID: userUID) { data, _ in
            box.data = data
            sem.signal()
        }

        guard sem.wait(timeout: .now() + timeoutSeconds) == .success,
              let data = box.data,
              let rawSamples = try? JSONDecoder().decode([HelperProcessRawSample].self, from: data) else {
            return nil
        }

        lock.lock()
        defer { lock.unlock() }

        let dtSec: Double
        if previousTimestampNs > 0 && t0 > previousTimestampNs {
            dtSec = Double(t0 - previousTimestampNs) * 1e-9
        } else {
            dtSec = 0
        }

        var nextPrev: [pid_t: PrevRaw] = [:]
        nextPrev.reserveCapacity(rawSamples.count)
        var metrics: [ProcessMetrics] = []
        metrics.reserveCapacity(rawSamples.count)

        for r in rawSamples {
            let curr = PrevRaw(
                userTimeNs: r.userTimeNs,
                sysTimeNs: r.sysTimeNs,
                pkgIdleWakeups: r.pkgIdleWakeups,
                interruptWakeups: r.interruptWakeups,
                diskReadBytes: r.diskReadBytes,
                diskWriteBytes: r.diskWriteBytes,
                startAbstime: r.startAbstime
            )
            nextPrev[r.pid] = curr

            var cpuPct = 0.0
            var idleW = 0.0
            var intrW = 0.0
            var diskR = 0.0
            var diskW = 0.0

            if dtSec > 0.05, let prev = previousByPID[r.pid], prev.startAbstime == r.startAbstime {
                let dUser = curr.userTimeNs >= prev.userTimeNs ? (curr.userTimeNs - prev.userTimeNs) : 0
                let dSys = curr.sysTimeNs >= prev.sysTimeNs ? (curr.sysTimeNs - prev.sysTimeNs) : 0
                cpuPct = (Double(dUser + dSys) / (dtSec * 1e9)) * 100.0

                let dIdle = curr.pkgIdleWakeups >= prev.pkgIdleWakeups ? (curr.pkgIdleWakeups - prev.pkgIdleWakeups) : 0
                let dIntr = curr.interruptWakeups >= prev.interruptWakeups ? (curr.interruptWakeups - prev.interruptWakeups) : 0
                idleW = Double(dIdle) / dtSec
                intrW = Double(dIntr) / dtSec

                let dRead = curr.diskReadBytes >= prev.diskReadBytes ? (curr.diskReadBytes - prev.diskReadBytes) : 0
                let dWrite = curr.diskWriteBytes >= prev.diskWriteBytes ? (curr.diskWriteBytes - prev.diskWriteBytes) : 0
                diskR = Double(dRead) / dtSec
                diskW = Double(dWrite) / dtSec
            }

            metrics.append(ProcessMetrics(
                pid: r.pid,
                ppid: r.ppid,
                uid: r.uid,
                name: r.name,
                executablePath: r.executablePath,
                cpuPercent: cpuPct,
                gpuPercent: gpuUsage[r.pid]?.gpuPercent ?? 0.0,
                idleWakeupsPerSec: idleW,
                interruptWakeupsPerSec: intrW,
                diskReadBytesPerSec: diskR,
                diskWriteBytesPerSec: diskW,
                physicalFootprintBytes: r.physicalFootprintBytes,
                fromSystemFallback: false
            ))
        }

        previousByPID = nextPrev
        previousTimestampNs = t0
        return metrics
    }

    public func restartSafeService(id: String, timeoutSeconds: Double = 5.0) -> (succeeded: Bool, message: String) {
        guard DamperHelperConstants.service(forID: id) != nil else {
            return (false, "Service '\(id)' is not on Damper's safe restart allowlist.")
        }
        if Self.isRunningInsideAppBundle && Self.serviceStatus() != .enabled {
            return (false, "The helper is off. Turn it on in Damper's Settings to restart system services.")
        }

        let conn = getOrCreateConnection()
        let sem = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var result: (Bool, String) = (false, "Timed out waiting for Damper helper.") }
        let box = Box()

        guard let proxy = conn.remoteObjectProxyWithErrorHandler({ err in
            box.result = (false, "Helper XPC error: \(err.localizedDescription)")
            sem.signal()
        }) as? DamperHelperXPCProtocol else {
            return (false, "Could not connect to Damper helper.")
        }

        proxy.restartSafeService(id) { ok, msg in
            box.result = (ok, msg)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + timeoutSeconds)
        return box.result
    }
}
