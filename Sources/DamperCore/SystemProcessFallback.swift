import Foundation

public struct SystemProcessRow: Sendable {
    public let pid: pid_t
    public let ppid: pid_t
    public let uid: uid_t
    public let cpuPercent: Double
    public let rssBytes: UInt64
    public let name: String
    public let executablePath: String
}

public enum SystemProcessFallback {
    /// Lightweight fallback for rootless visibility into system UIDs (WindowServer, coreaudiod, mds_stores)
    /// when the optional privileged SMAppService helper is not installed.
    public static func sampleNonUserProcesses(excludingUID userUID: uid_t) -> [SystemProcessRow] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid=,ppid=,uid=,pcpu=,rss=,comm="]

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return []
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else {
            return []
        }

        return parsePSOutput(text, excludingUID: userUID)
    }

    public static func parsePSOutput(_ text: String, excludingUID userUID: uid_t) -> [SystemProcessRow] {
        var rows: [SystemProcessRow] = []
        for rawLine in text.split(separator: "\n") {
            let trimmed = rawLine.drop(while: { $0 == " " || $0 == "\t" })
            guard !trimmed.isEmpty else { continue }

            // Parse first 5 whitespace-separated fields; the 6th (comm) may contain spaces.
            var idx = trimmed.startIndex
            var fields: [Substring] = []
            fields.reserveCapacity(5)

            for _ in 0..<5 {
                while idx < trimmed.endIndex && (trimmed[idx] == " " || trimmed[idx] == "\t") {
                    idx = trimmed.index(after: idx)
                }
                let start = idx
                while idx < trimmed.endIndex && trimmed[idx] != " " && trimmed[idx] != "\t" {
                    idx = trimmed.index(after: idx)
                }
                if start < idx {
                    fields.append(trimmed[start..<idx])
                }
            }

            guard fields.count == 5,
                  let pid = pid_t(fields[0]),
                  let ppid = pid_t(fields[1]),
                  let uid = uid_t(fields[2]),
                  uid != userUID else {
                continue
            }

            let cpuString = fields[3].replacingOccurrences(of: ",", with: ".")
            let cpu = Double(cpuString) ?? 0.0
            let rssKB = UInt64(fields[4]) ?? 0

            while idx < trimmed.endIndex && (trimmed[idx] == " " || trimmed[idx] == "\t") {
                idx = trimmed.index(after: idx)
            }
            let comm = String(trimmed[idx...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let name = comm.isEmpty ? "pid \(pid)" : URL(fileURLWithPath: comm).lastPathComponent

            rows.append(SystemProcessRow(
                pid: pid,
                ppid: ppid,
                uid: uid,
                cpuPercent: cpu,
                rssBytes: rssKB * 1024,
                name: name,
                executablePath: comm
            ))
        }
        return rows
    }
}
