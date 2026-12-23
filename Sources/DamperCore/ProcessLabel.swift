import Darwin
import Foundation

/// Tells apart processes that share a name: `node` becomes `node · dj-claude-mcp`, and ten `claude`
/// become ten project folders. Reads only the user's own processes, and never shows the arguments
/// themselves (they can hold tokens): just the file name of the script.
public enum ProcessLabel {
    private static let interpreters: Set<String> = [
        "node", "bun", "deno", "python", "python3", "ruby", "perl", "java", "bash", "zsh", "sh",
    ]

    public static func title(for process: ProcessMetrics) -> String {
        let name = AppGrouper.friendlyDisplayName(for: process.name)
        guard isInterpreter(process.name), let script = scriptName(in: arguments(of: process.pid)) else { return name }
        return "\(name) · \(script)"
    }

    /// Last folder of the process's working directory, when it says something.
    public static func workingFolder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        guard path.count > 1, path != NSHomeDirectory() else { return nil }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    static func isInterpreter(_ name: String) -> Bool {
        let base = name.lowercased()
        return interpreters.contains(base) || base.hasPrefix("python3.")
    }

    /// First argument that is a file rather than an option.
    static func scriptName(in arguments: [String]) -> String? {
        for arg in arguments.dropFirst() {
            if arg == "-c" || arg == "-e" || arg == "--eval" { return nil }
            if arg == "-m" { continue }
            if arg.hasPrefix("-") || arg.isEmpty || arg.contains("=") { continue }
            let file = URL(fileURLWithPath: arg).lastPathComponent
            return file.count <= 40 ? file : nil
        }
        return nil
    }

    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }

        // Layout: argc, executable path, padding zeros, then argc zero-terminated arguments.
        let argc = buffer.withUnsafeBytes { Int($0.loadUnaligned(as: Int32.self)) }
        let end = min(size, buffer.count)
        var i = MemoryLayout<Int32>.size
        while i < end, buffer[i] != 0 { i += 1 }
        while i < end, buffer[i] == 0 { i += 1 }
        var out: [String] = []
        while i < end, out.count < min(argc, 12) {
            let start = i
            while i < end, buffer[i] != 0 { i += 1 }
            out.append(String(decoding: buffer[start..<i], as: UTF8.self))
            i += 1
        }
        return out
    }
}
