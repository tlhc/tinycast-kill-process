import CryptoKit
import Foundation

/// A process as the last sample saw it.
struct RunningProcess: Equatable, Sendable {
    let pid: Int32
    let parent: Int32
    /// In percent of one core.
    let cpu: Double
    /// In bytes.
    let memory: UInt64
    let path: String
    /// Microseconds since 1970, or nil when the process belongs to another user.
    let started: UInt64?

    var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    /// The outermost app the executable is in.
    var bundle: String? {
        path.firstRange(of: ".app/").map { path[..<$0.lowerBound] + ".app" }
    }

    var appName: String? {
        bundle.flatMap { $0.split(separator: "/").last }.map { String($0.dropLast(4)) }
    }

    /// Whether this is the program the app itself runs, not a helper from inside its bundle.
    var isApp: Bool { bundle.map { path == "\($0)/Contents/MacOS/\(name)" } ?? false }

    /// False once another process has the process ID.
    var isRunning: Bool { started != nil && Self.startTime(of: pid) == started }

    /// What Tinycast checks before it acts, or nil once this process has exited.
    var instance: ExtensionWire.ProcessInstance? {
        guard isRunning, let started, let token = Self.auditToken(of: pid) else { return nil }
        let fingerprint = Data(withUnsafeBytes(of: token) { SHA256.hash(data: $0) })
        return .init(pid: pid, startedAtMicroseconds: started, auditIdentity: fingerprint)
    }

    /// `ps` is setuid, so unlike libproc it knows the use of other users' processes too.
    static func all() async throws -> [RunningProcess] {
        let ps = Process()
        let output = Pipe()
        ps.executableURL = URL(filePath: "/bin/ps")
        ps.arguments = ["-wwaxo", "pid=,ppid=,pcpu=,rss=,comm="]
        ps.environment = ["LC_ALL": "en_US.UTF-8"]
        ps.standardOutput = output
        try ps.run()
        let text = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        ps.waitUntilExit()
        guard ps.terminationStatus == 0 else { throw CocoaError(.executableLoad) }
        return text.split(separator: "\n").compactMap(PSLine.init).filter { $0.pid != ps.processIdentifier }.map {
            RunningProcess(
                pid: $0.pid, parent: $0.parent, cpu: $0.cpu, memory: footprint(of: $0.pid) ?? $0.memory,
                path: executable(of: $0.pid) ?? $0.command, started: startTime(of: $0.pid))
        }
    }

    private static func startTime(of pid: Int32) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    private static func executable(of pid: Int32) -> String? {
        withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { path in
            guard proc_pidpath(pid, path.baseAddress, UInt32(path.count)) > 0 else { return nil }
            return path.baseAddress.map { String(cString: $0) }
        }
    }

    /// What Activity Monitor shows as memory; the resident size `ps` prints counts shared pages.
    private static func footprint(of pid: Int32) -> UInt64? {
        var usage = rusage_info_v0()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        return result == 0 ? usage.ri_phys_footprint : nil
    }

    private static func auditToken(of pid: Int32) -> audit_token_t? {
        var port: mach_port_name_t = 0
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        let words = MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(words)
        let result = withUnsafeMutablePointer(to: &token) {
            $0.withMemoryRebound(to: integer_t.self, capacity: words) {
                task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? token : nil
    }
}

/// `pid ppid pcpu rss comm`.
struct PSLine {
    let pid: Int32
    let parent: Int32
    let cpu: Double
    let memory: UInt64
    let command: String

    init?(_ line: some StringProtocol) {
        let fields = line.split(separator: " ", maxSplits: 4)
        guard fields.count == 5, let pid = Int32(fields[0]), let parent = Int32(fields[1]),
            let cpu = Double(fields[2]), let kilobytes = UInt64(fields[3]), fields[4] != "<defunct>"
        else { return nil }
        self.pid = pid
        self.parent = parent
        self.cpu = cpu
        memory = kilobytes * 1024
        command = String(fields[4])
    }
}
