import Foundation
import Security

public struct SafeRestartableService: Sendable, Codable, Identifiable {
    public let id: String
    public let displayName: String
    public let processName: String
    public let launchdTarget: String
    public let summary: String

    public init(id: String, displayName: String, processName: String, launchdTarget: String, summary: String) {
        self.id = id
        self.displayName = displayName
        self.processName = processName
        self.launchdTarget = launchdTarget
        self.summary = summary
    }
}

public enum DamperHelperConstants {
    public static let plistName = "com.christianfigueiredo.damper.helper.plist"
    public static let machServiceName = "com.christianfigueiredo.damper.helper"
    public static let helperVersion = "0.5.3"

    /// Default Team ID embedded in official releases; open-source builders can override via Info.plist (`DamperTeamID`).
    public static let defaultTeamID = "ZL7RKG6BKR"
    public static let allowedClientBundleIDs = [
        "com.christianfigueiredo.damper",
        "com.christianfigueiredo.damper.cli",
    ]

    /// Hardcoded narrow allowlist of safe, user-recoverable macOS services that the opt-in
    /// privileged helper is permitted to restart. NEVER includes WindowServer, loginwindow, or kernel_task.
    public static let allowedServices: [SafeRestartableService] = [
        SafeRestartableService(
            id: "coreaudiod",
            displayName: "Core Audio (coreaudiod)",
            processName: "coreaudiod",
            launchdTarget: "system/com.apple.audio.coreaudiod",
            summary: "Restarts macOS audio daemon to clear stuck sleep assertions or runaway audio wakeups."
        ),
        SafeRestartableService(
            id: "mds_stores",
            displayName: "Spotlight Indexer (mds_stores)",
            processName: "mds_stores",
            launchdTarget: "system/com.apple.metadata.mds.stores",
            summary: "Restarts Spotlight's store worker if indexing stalls."
        ),
        SafeRestartableService(
            id: "bluetoothd",
            displayName: "Bluetooth Daemon (bluetoothd)",
            processName: "bluetoothd",
            launchdTarget: "system/com.apple.bluetoothd",
            summary: "Restarts Bluetooth stack if a peripheral keeps waking the Mac."
        ),
    ]

    public static func service(forID id: String) -> SafeRestartableService? {
        allowedServices.first { $0.id == id }
    }

    public static func service(forProcessName name: String) -> SafeRestartableService? {
        allowedServices.first { $0.processName == name }
    }
}

public enum DamperHelperSecurity {
    /// Builds a macOS code-signing requirement string pinning both Bundle Identifier and Apple Team ID
    /// for `NSXPCConnection.setCodeSigningRequirement(_:)`.
    public static func clientRequirement(
        teamID: String = DamperHelperConstants.defaultTeamID,
        bundleIdentifiers: [String] = DamperHelperConstants.allowedClientBundleIDs
    ) -> String {
        let idClause = bundleIdentifiers
            .map { "identifier \"\($0)\"" }
            .joined(separator: " or ")
        return "(\(idClause)) and anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\""
    }

    /// Validates that a requirement string parses cleanly under Security.framework (`SecRequirementCreateWithString`).
    public static func isValidRequirement(_ requirementString: String) -> Bool {
        var req: SecRequirement?
        return SecRequirementCreateWithString(requirementString as CFString, SecCSFlags(rawValue: 0), &req) == errSecSuccess
    }
}

/// Codable payload returned by the privileged helper for each non-user process.
public struct HelperProcessRawSample: Sendable, Codable {
    public let pid: pid_t
    public let ppid: pid_t
    public let uid: uid_t
    public let name: String
    public let executablePath: String
    public let startAbstime: UInt64
    public let userTimeNs: UInt64
    public let sysTimeNs: UInt64
    public let pkgIdleWakeups: UInt64
    public let interruptWakeups: UInt64
    public let diskReadBytes: UInt64
    public let diskWriteBytes: UInt64
    public let physicalFootprintBytes: UInt64

    public init(
        pid: pid_t,
        ppid: pid_t,
        uid: uid_t,
        name: String,
        executablePath: String,
        startAbstime: UInt64,
        userTimeNs: UInt64,
        sysTimeNs: UInt64,
        pkgIdleWakeups: UInt64,
        interruptWakeups: UInt64,
        diskReadBytes: UInt64,
        diskWriteBytes: UInt64,
        physicalFootprintBytes: UInt64
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.name = name
        self.executablePath = executablePath
        self.startAbstime = startAbstime
        self.userTimeNs = userTimeNs
        self.sysTimeNs = sysTimeNs
        self.pkgIdleWakeups = pkgIdleWakeups
        self.interruptWakeups = interruptWakeups
        self.diskReadBytes = diskReadBytes
        self.diskWriteBytes = diskWriteBytes
        self.physicalFootprintBytes = physicalFootprintBytes
    }
}

/// Narrow, allowlisted XPC protocol implemented by `damper-helper`.
@objc public protocol DamperHelperXPCProtocol {
    func ping(reply: @escaping (String, Int32) -> Void)
    func sampleSystemProcesses(excludingUID: UInt32, reply: @escaping (Data?, String?) -> Void)
    func restartSafeService(_ serviceID: String, reply: @escaping (Bool, String) -> Void)
}
