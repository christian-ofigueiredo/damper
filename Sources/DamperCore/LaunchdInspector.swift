import Foundation

public enum LaunchdDomain: String, Sendable, Codable {
    case userAgent = "user-agent"
    case globalAgent = "global-agent"
    case globalDaemon = "global-daemon"
    case systemAgent = "system-agent"
    case systemDaemon = "system-daemon"
}

public struct LaunchdInfo: Sendable, Codable {
    public let label: String
    public let plistPath: String
    public let domain: LaunchdDomain
    public let executablePath: String
    public let keepAlive: Bool
    public let runAtLoad: Bool
    /// True if killing this process will likely cause launchd to immediately respawn it.
    public let willRespawnOnKill: Bool
    public let respawnHint: String?
}

/// Inspects macOS launchd LaunchAgent / LaunchDaemon plists to warn the user before killing
/// a `KeepAlive` background agent that macOS will immediately respawn.
public final class LaunchdInspector: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedEntries: [LaunchdInfo]?
    private var cachedAt: Date?
    private let cacheTTL: TimeInterval = 60.0

    public init() {}

    public static func parsePlistData(
        _ data: Data,
        plistPath: String,
        domain: LaunchdDomain
    ) -> LaunchdInfo? {
        guard let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = raw as? [String: Any],
              let label = dict["Label"] as? String else {
            return nil
        }

        let execPath: String
        if let prog = dict["Program"] as? String, !prog.isEmpty {
            execPath = prog
        } else if let args = dict["ProgramArguments"] as? [String], let first = args.first, !first.isEmpty {
            execPath = first
        } else {
            execPath = ""
        }

        var keepAlive = false
        var willRespawn = false
        if let kaBool = dict["KeepAlive"] as? Bool {
            keepAlive = kaBool
            willRespawn = kaBool
        } else if let kaDict = dict["KeepAlive"] as? [String: Any], !kaDict.isEmpty {
            keepAlive = true
            // Common KeepAlive conditions like SuccessfulExit=false or Crashed=true trigger on SIGTERM/SIGKILL.
            if let succExit = kaDict["SuccessfulExit"] as? Bool, succExit == false {
                willRespawn = true
            } else if let crashed = kaDict["Crashed"] as? Bool, crashed == true {
                willRespawn = true
            } else {
                willRespawn = true
            }
        }

        let runAtLoad = (dict["RunAtLoad"] as? Bool) ?? false

        let hint: String?
        if willRespawn {
            hint = "Managed by launchd (\(label)) with KeepAlive enabled — killing it will cause macOS to immediately respawn it. Inspect \(plistPath) or unload via launchctl if unwanted."
        } else {
            hint = nil
        }

        return LaunchdInfo(
            label: label,
            plistPath: plistPath,
            domain: domain,
            executablePath: execPath,
            keepAlive: keepAlive,
            runAtLoad: runAtLoad,
            willRespawnOnKill: willRespawn,
            respawnHint: hint
        )
    }

    public func lookup(executablePath: String, processName: String = "") -> LaunchdInfo? {
        guard !executablePath.isEmpty || !processName.isEmpty else { return nil }
        let entries = loadAllEntries()
        let standardized = executablePath.isEmpty
            ? ""
            : URL(fileURLWithPath: executablePath).standardizedFileURL.path

        if !standardized.isEmpty {
            if let exact = entries.first(where: {
                !$0.executablePath.isEmpty &&
                URL(fileURLWithPath: $0.executablePath).standardizedFileURL.path == standardized
            }) {
                return exact
            }
        }

        // Secondary match: executable inside same .app bundle declared by the LaunchAgent.
        if let appBundle = AppGrouper.enclosingAppBundlePath(from: standardized) {
            if let bundleMatch = entries.first(where: {
                !$0.executablePath.isEmpty && $0.executablePath.hasPrefix(appBundle + "/")
            }) {
                return bundleMatch
            }
        }

        // Tertiary match for system daemons where proc_pidpath returned empty due to EPERM: match binary name.
        if !processName.isEmpty {
            if let nameMatch = entries.first(where: {
                !$0.executablePath.isEmpty &&
                URL(fileURLWithPath: $0.executablePath).lastPathComponent == processName
            }) {
                return nameMatch
            }
        }

        return nil
    }

    private func loadAllEntries() -> [LaunchdInfo] {
        lock.lock()
        if let cached = cachedEntries, let at = cachedAt, Date().timeIntervalSince(at) < cacheTTL {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let home = NSHomeDirectory()
        let directories: [(String, LaunchdDomain)] = [
            ("\(home)/Library/LaunchAgents", .userAgent),
            ("/Library/LaunchAgents", .globalAgent),
            ("/Library/LaunchDaemons", .globalDaemon),
            ("/System/Library/LaunchAgents", .systemAgent),
            ("/System/Library/LaunchDaemons", .systemDaemon),
        ]

        var all: [LaunchdInfo] = []
        let fm = FileManager.default
        for (dirPath, domain) in directories {
            guard let files = try? fm.contentsOfDirectory(atPath: dirPath) else { continue }
            for file in files where file.hasSuffix(".plist") {
                let fullPath = "\(dirPath)/\(file)"
                guard let data = fm.contents(atPath: fullPath),
                      let info = Self.parsePlistData(data, plistPath: fullPath, domain: domain) else {
                    continue
                }
                all.append(info)
            }
        }

        lock.lock()
        cachedEntries = all
        cachedAt = Date()
        lock.unlock()
        return all
    }
}
