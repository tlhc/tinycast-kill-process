import Foundation
import Testing

@testable import KillProcess

private func process(
    _ pid: Int32, _ path: String, cpu: Double = 0, memory: UInt64 = 0, parent: Int32 = 1
) -> RunningProcess {
    RunningProcess(pid: pid, parent: parent, cpu: cpu, memory: memory, path: path, started: UInt64(pid))
}

private let chrome = "/Applications/Google Chrome.app/Contents"
private let browser = [
    process(12, "\(chrome)/Frameworks/Helper.app/Contents/MacOS/Helper", cpu: 30, memory: 300, parent: 10),
    process(10, "\(chrome)/MacOS/Google Chrome", cpu: 5, memory: 500),
    process(11, "\(chrome)/Frameworks/Helper.app/Contents/MacOS/Helper", cpu: 1, memory: 200, parent: 10),
]

struct ProcessTests {
    @Test func readsALineOfPS() throws {
        let line = "  501     1  12.5 1048576 /Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        let found = try #require(PSLine(line))
        #expect(found.pid == 501)
        #expect(found.parent == 1)
        #expect(found.cpu == 12.5)
        #expect(found.memory == 1 << 30)
        #expect(found.command == "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    }

    @Test(arguments: ["", "PID PPID CPU", "  90    1   0.0      0 <defunct>"])
    func skipsWhatIsNoRunningProcess(line: String) {
        #expect(PSLine(line) == nil)
    }

    @Test func anAppAndItsHelpersAreOneRow() throws {
        let rows = Row.all(of: browser, grouped: true, sort: .cpu, appsFirst: false)
        let row = try #require(rows.first)
        #expect(rows.count == 1)
        #expect(row.title == "Google Chrome")
        #expect(row.main.pid == 10)
        #expect(row.members.count == 3)
        #expect(row.cpu == 36)
        #expect(row.memory == 1000)
        #expect(row.isApp)
    }

    @Test func withoutGroupingEveryProcessIsARow() {
        let rows = Row.all(of: browser, grouped: false, sort: .cpu, appsFirst: false)
        #expect(rows.map(\.title) == ["Helper", "Google Chrome", "Helper"])
        #expect(rows.map(\.isApp) == [false, true, false])
    }

    @Test func anAppIsNamedAfterItsBundle() {
        let code = process(20, "/Applications/Visual Studio Code.app/Contents/MacOS/Electron")
        let row = Row.all(of: [code], grouped: true, sort: .cpu, appsFirst: false).first
        #expect(row?.title == "Visual Studio Code")
        #expect(code.name == "Electron")
    }

    @Test func aHelperOnItsOwnIsNotItsApp() {
        let helper = process(21, "\(chrome)/Frameworks/Updater.app/Contents/MacOS/Updater")
        let row = Row.all(of: [helper], grouped: true, sort: .cpu, appsFirst: false).first
        #expect(row?.title == "Updater")
        #expect(row?.isApp == false)
    }

    @Test func tiesKeepAFixedOrder() {
        let processes = [
            process(4, "/opt/b"), process(3, "/opt/a"), process(2, "/opt/a"),
            process(5, "/opt/c", memory: 9), process(6, "/opt/d", cpu: 1),
        ]
        func pids(_ sort: Row.Sort) -> [Int32] {
            Row.all(of: processes, grouped: true, sort: sort, appsFirst: false).map(\.main.pid)
        }
        #expect(pids(.cpu) == [6, 5, 2, 3, 4])
        #expect(pids(.memory) == [5, 6, 2, 3, 4])
    }

    @Test func appsCanComeFirst() {
        let processes = browser + [process(30, "/opt/busy", cpu: 99)]
        let titles = Row.all(of: processes, grouped: true, sort: .cpu, appsFirst: true).map(\.title)
        #expect(titles == ["Google Chrome", "busy"])
    }

    @Test func readsTheRealProcesses() async throws {
        let all = try await RunningProcess.all()
        let own = try #require(all.first { $0.pid == getpid() })
        #expect(own.parent == getppid())
        #expect(own.path == Bundle.main.executablePath || FileManager.default.fileExists(atPath: own.path))
        #expect(own.memory > 1 << 20)
        let age = Date.now.timeIntervalSince1970 - Double(try #require(own.started)) / 1_000_000
        #expect((0..<3600).contains(age))
        let launchd = try #require(all.first { $0.pid == 1 })
        #expect(launchd.path == "/sbin/launchd")
        #expect(launchd.started == nil)
    }

    @Test func anIdentityBelongsToOneRunOfAProcess() async throws {
        let child = try Child()
        let running = try await child.running()
        let instance = try #require(running.instance)
        #expect(instance.pid == child.pid)
        #expect(instance.startedAtMicroseconds == running.started)
        #expect(instance.auditIdentity.count == 32)
        #expect(running.isRunning)
        child.end()
        #expect(running.instance == nil)
        #expect(!running.isRunning)
    }

    @Test func aReusedProcessIDIsAnotherProcess() async throws {
        let child = try Child()
        defer { child.end() }
        let running = try await child.running()
        let earlier = RunningProcess(
            pid: running.pid, parent: 1, cpu: 0, memory: 0, path: running.path,
            started: running.started.map { $0 - 1 })
        #expect(earlier.instance == nil)
        #expect(!earlier.isRunning)
    }
}

/// A process this test started, so ending it hurts nobody.
final class Child: Sendable {
    private let task: Process
    var pid: Int32 { task.processIdentifier }

    init() throws {
        task = Process()
        task.executableURL = URL(filePath: "/bin/sleep")
        task.arguments = ["60"]
        try task.run()
    }

    func running() async throws -> RunningProcess {
        try #require(try await RunningProcess.all().first { $0.pid == pid })
    }

    func end() {
        task.terminate()
        task.waitUntilExit()
    }
}
