import Foundation

/// Reads macOS system processes (WindowServer, coreaudiod, mds_stores…) without root.
///
/// `/bin/ps` is asked only for the PIDs `proc_pid_rusage` refuses, and only for their accumulated
/// CPU time (about 17 ms of CPU for 250 processes, against 61 ms for a full `ps -ax`). CPU % is the
/// difference between two readings, so it is exact over the interval instead of `ps`'s decaying average.
public final class SystemProcessSampler: @unchecked Sendable {
    public struct Row: Sendable, Equatable {
        public let pid: pid_t
        public let ppid: pid_t
        public let uid: uid_t
        public let cpuSeconds: Double
        public let rssBytes: UInt64
        public let executablePath: String

        public var name: String {
            executablePath.isEmpty ? "pid \(pid)" : URL(fileURLWithPath: executablePath).lastPathComponent
        }
    }

    /// Two readings closer than this are too coarse for `ps`'s 10 ms clock.
    private static let shortestInterval = 0.3

    private let lock = NSLock()
    private var previous: [pid_t: Row] = [:]
    private var previousAt: UInt64 = 0
    private var latest: [ProcessMetrics] = []

    public init() {}

    /// Forgets old readings and takes a fresh starting point.
    public func prime(pids: [pid_t]) {
        lock.lock()
        defer { lock.unlock() }
        latest = []
        previous = Self.read(pids: pids)
        previousAt = previous.isEmpty ? 0 : DispatchTime.now().uptimeNanoseconds
    }

    /// Returns system-process rates, running `ps` only when the last reading is older than `refreshAfter`.
    public func sample(pids: [pid_t], refreshAfter: Double) -> [ProcessMetrics] {
        lock.lock()
        defer { lock.unlock() }

        let now = DispatchTime.now().uptimeNanoseconds
        let age = previousAt == 0 ? Double.infinity : Double(now - previousAt) * 1e-9
        let due = latest.isEmpty ? age >= Self.shortestInterval : age >= refreshAfter
        if due {
            let rows = Self.read(pids: pids)
            if !rows.isEmpty {
                let elapsed = age.isFinite ? age : 0
                latest = elapsed > 0 ? Self.rates(from: previous, to: rows, elapsedSeconds: elapsed) : []
                previous = rows
                previousAt = now
            }
        }
        let alive = Set(pids)
        return latest.filter { alive.contains($0.pid) }
    }

    static func rates(from old: [pid_t: Row], to new: [pid_t: Row], elapsedSeconds: Double) -> [ProcessMetrics] {
        new.values.map { row in
            var cpu = 0.0
            // Same PID, same program and a clock that did not go back: otherwise the PID was reused.
            if let before = old[row.pid], before.executablePath == row.executablePath, row.cpuSeconds >= before.cpuSeconds {
                cpu = (row.cpuSeconds - before.cpuSeconds) / elapsedSeconds * 100.0
            }
            return ProcessMetrics(
                pid: row.pid,
                ppid: row.ppid,
                uid: row.uid,
                name: row.name,
                executablePath: row.executablePath,
                cpuPercent: cpu,
                gpuPercent: 0,
                idleWakeupsPerSec: 0,
                interruptWakeupsPerSec: 0,
                diskReadBytesPerSec: 0,
                diskWriteBytesPerSec: 0,
                physicalFootprintBytes: row.rssBytes,
                fromSystemFallback: true
            )
        }
    }

    private static func read(pids: [pid_t]) -> [pid_t: Row] {
        guard !pids.isEmpty else { return [:] }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-o", "pid=,ppid=,uid=,time=,rss=,comm=", "-p", pids.map(String.init).joined(separator: ",")]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        // `ps -p` exits with 1 when any listed PID has just ended, so the status is not checked.
        proc.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self))
    }

    static func parse(_ text: String) -> [pid_t: Row] {
        var rows: [pid_t: Row] = [:]
        for line in text.split(separator: "\n") {
            // The command is last and may contain spaces.
            let f = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard f.count >= 5,
                  let pid = pid_t(f[0]), let ppid = pid_t(f[1]), let uid = uid_t(f[2]),
                  let cpu = parseCPUTime(f[3]), let rssKB = UInt64(f[4]) else { continue }
            let path = f.count > 5 ? f[5].trimmingCharacters(in: .whitespaces) : ""
            rows[pid] = Row(pid: pid, ppid: ppid, uid: uid, cpuSeconds: cpu, rssBytes: rssKB * 1024, executablePath: path)
        }
        return rows
    }

    /// `1296:22.15` is minutes and seconds. Some locales print a decimal comma.
    static func parseCPUTime(_ text: some StringProtocol) -> Double? {
        var total = 0.0
        for part in text.split(separator: ":") {
            guard let v = Double(part.replacingOccurrences(of: ",", with: ".")) else { return nil }
            total = total * 60 + v
        }
        return total
    }
}
