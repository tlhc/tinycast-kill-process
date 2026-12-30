import AppKit
import Foundation
import Testing

@testable import KillProcess

@Suite(.serialized) struct ScreenTests {
    @Test func listsProcessesWithTheirUse() async throws {
        let tinycast = FakeTinycast([
            .fixture(10, "/opt/quiet", memory: 2 << 30),
            .fixture(11, "/opt/busy", cpu: 12.34, memory: 1 << 20),
            .fixture(1, "/sbin/launchd", started: nil),
        ])
        try tinycast.start()
        let list = try tinycast.list()
        #expect(list.sections.map(\.title) == ["Processes"])
        #expect(list.sections.first?.subtitle == "3 running")
        #expect(list.items.map(\.title) == ["busy", "quiet", "launchd"])
        #expect(list.items[0].accessories == [.text("12.3%"), .text("1 MB")])
        #expect(list.items[1].accessories == [.text("0.0%"), .text("2 GB")])
        #expect(list.items[0].actions.first?.title == "Kill")
        #expect(list.items[2].actions.map(\.title) == ["Copy Path", "Reload", "Turn Off App Grouping"])
        #expect(list.items[0].subtitle == nil)
        #expect(!list.handlesSearch)
    }

    @Test func showsAndSearchesWhatThePreferencesAskFor() async throws {
        let tinycast = FakeTinycast([.fixture(10, "/opt/tools/busy")])
        try tinycast.start(["show-pids": .bool(true), "show-paths": .bool(true)])
        #expect(try tinycast.list().items.first?.subtitle == "10 - /opt/tools/busy")
        #expect(try tinycast.reload().items.first?.keywords == nil)

        let searching = FakeTinycast([.fixture(10, "/opt/tools/busy")])
        try searching.start(["search-pids": .bool(true), "search-paths": .bool(true)])
        #expect(try searching.list().items.first?.keywords == ["10", "/opt/tools/busy"])
    }

    @Test func aGroupSaysHowManyProcessesItHas() async throws {
        let app = "/Applications/Editor.app/Contents"
        let tinycast = FakeTinycast([
            .fixture(10, "\(app)/MacOS/Electron"), .fixture(11, "\(app)/Frameworks/Renderer"),
        ])
        try tinycast.start()
        let row = try #require(try tinycast.list().items.first)
        #expect(row.title == "Editor")
        #expect(row.subtitle == "2 processes")
        #expect(row.keywords == ["Electron", "Renderer"])
        #expect(row.image == .init(.fileIcon("/Applications/Editor.app")))
    }

    /// `ps` knows only the name of a process that just exited or whose file was replaced.
    /// Tinycast stops an extension that sends an icon path like that.
    @Test func aProcessWithoutAFullPathIsListed() async throws {
        let tinycast = FakeTinycast([.fixture(10, "lsof")])
        try tinycast.start()
        let row = try #require(try tinycast.list().items.first)
        #expect(row.title == "lsof")
        #expect(row.image == .symbol("terminal"))
    }

    /// Tinycast takes no message over 8 MB.
    @Test func aListThatIsTooLongLosesItsEnd() async throws {
        let tinycast = FakeTinycast((1...12000).map { .fixture($0, "/opt/tool\($0)", cpu: Double($0)) })
        try tinycast.start()
        let list = try tinycast.list()
        #expect(list.items.count == 6000)
        #expect(list.items.first?.title == "tool12000")
    }

    @Test func killingEndsTheProcessThenReportsIt() async throws {
        let child = try Child()
        let running = try await child.running()
        let tinycast = FakeTinycast([running])
        try tinycast.start()
        try tinycast.act("Kill", on: 0, of: tinycast.list())
        try tinycast.expect(.processAction(.terminate, targets: [try #require(running.instance)])) {
            child.end()
            return try outcome(.requested, running)
        }
        try tinycast.expect(.closePalette)
        try tinycast.expect(.showHUD("Killed sleep"))
    }

    @Test func aProcessThatIgnoresTheSignalIsReported() async throws {
        let child = try Child()
        defer { child.end() }
        let running = try await child.running()
        let tinycast = FakeTinycast([running])
        try tinycast.start()
        try tinycast.act("Kill", on: 0, of: tinycast.list())
        try tinycast.expect(.processAction(.terminate, targets: [try #require(running.instance)])) {
            try outcome(.requested, running)
        }
        try tinycast.expect(.closePalette)
        try tinycast.expect(.showHUD("sleep is still running. Force Kill ends it."))
    }

    @Test func decliningChangesNothing() async throws {
        let child = try Child()
        defer { child.end() }
        let running = try await child.running()
        let tinycast = FakeTinycast([running])
        try tinycast.start()
        try tinycast.act("Force Kill", on: 0, of: tinycast.list())
        try tinycast.expect(.processAction(.forceTerminate, targets: [try #require(running.instance)])) { nil }
        #expect(try tinycast.reload().items.count == 1)
    }

    @Test func aProcessThatIsGoneIsNotTouched() async throws {
        let child = try Child()
        let running = try await child.running()
        child.end()
        let tinycast = FakeTinycast([running])
        try tinycast.start()
        try tinycast.act("Kill", on: 0, of: tinycast.list())
        try tinycast.expect(.showHUD("sleep has already exited."))
    }

    @Test(arguments: [
        (ExtensionWire.ProcessActionResult.Outcome.protected, "Tinycast doesn't end system processes such as sleep."),
        (.stale, "sleep has already exited."),
        (.denied, "macOS didn't allow ending sleep."),
    ])
    func saysWhyNothingWasEnded(result: ExtensionWire.ProcessActionResult.Outcome, text: String) async throws {
        let child = try Child()
        defer { child.end() }
        let running = try await child.running()
        let tinycast = FakeTinycast([running])
        try tinycast.start()
        try tinycast.act("Kill", on: 0, of: tinycast.list())
        try tinycast.expect(.processAction(.terminate, targets: [try #require(running.instance)])) {
            try outcome(result, running)
        }
        try tinycast.expect(.showHUD(text))
    }

    @Test func killAllAsksForEightAtATime() async throws {
        let children = try (0..<10).map { _ in try Child() }
        defer { children.forEach { $0.end() } }
        let pids = Set(children.map(\.pid))
        let running = try await RunningProcess.all().filter { pids.contains($0.pid) }
        let tinycast = FakeTinycast(running)
        try tinycast.start()
        let list = try tinycast.list()
        #expect(list.items.count == 10)
        try tinycast.act("Kill All 10 sleep Processes", on: 0, of: list)
        var asked: [Int32] = []
        for count in [8, 2] {
            guard case .request(let request) = try tinycast.receive(),
                case .processAction(.terminate, let targets) = request.call
            else { throw CocoaError(.coderReadCorrupt) }
            #expect(targets.count == count)
            asked += targets.map(\.pid)
            for child in children where targets.contains(where: { $0.pid == child.pid }) { child.end() }
            try tinycast.reply(to: request, outcomes(.requested, targets))
        }
        #expect(Set(asked) == pids)
        try tinycast.expect(.closePalette)
        try tinycast.expect(.showHUD("Killed 10 sleep processes"))
    }

    @Test func killAllCountsOnlyWhatEnded() async throws {
        let children = try (0..<10).map { _ in try Child() }
        defer { children.forEach { $0.end() } }
        let pids = Set(children.map(\.pid))
        let running = try await RunningProcess.all().filter { pids.contains($0.pid) }
        let tinycast = FakeTinycast(running)
        try tinycast.start()
        try tinycast.act("Kill All 10 sleep Processes", on: 0, of: tinycast.list())
        guard case .request(let first) = try tinycast.receive(),
            case .processAction(.terminate, let targets) = first.call
        else { throw CocoaError(.coderReadCorrupt) }
        // One of the eight ignores the signal, and the user declines the other two.
        for child in children where targets.dropFirst().contains(where: { $0.pid == child.pid }) { child.end() }
        try tinycast.reply(to: first, outcomes(.requested, targets))
        guard case .request(let second) = try tinycast.receive() else { throw CocoaError(.coderReadCorrupt) }
        try tinycast.reply(to: second, nil)
        try tinycast.expect(.closePalette)
        try tinycast.expect(.showHUD("Killed 7 of 10 sleep processes."))
    }

    @Test(.timeLimit(.minutes(1))) func aCallThatCannotBeSentFails() async throws {
        let (input, output) = (Pipe(), Pipe())
        let tinycast = Tinycast(input: input.fileHandleForReading, output: output.fileHandleForWriting)
        let huge = String(repeating: "x", count: ExtensionWire.maximumFrameBytes)
        await #expect(throws: (any Error).self) { try await tinycast.call(.copy(text: huge)) }
        try input.fileHandleForWriting.close()
    }

    @Test func onlyAnAppCanRestart() async throws {
        let child = try Child()
        defer { child.end() }
        let running = try await child.running()
        let app = RunningProcess(
            pid: running.pid, parent: 1, cpu: 1, memory: 0,
            path: "/Applications/Editor.app/Contents/MacOS/Editor", started: running.started)
        let tinycast = FakeTinycast([app, .fixture(11, "/opt/tool")])
        try tinycast.start()
        let list = try tinycast.list()
        #expect(!list.items[1].actions.contains { $0.title.contains("Restart") })
        try tinycast.act("Restart", on: 0, of: list)
        try tinycast.expect(.processAction(.restart, targets: [try #require(running.instance)])) {
            try outcome(.restarted, running)
        }
        try tinycast.expect(.closePalette)
        try tinycast.expect(.showHUD("Restarted Editor"))
    }

    @Test(arguments: ["Go back to the launcher", "Clear the search", "Keep the search"])
    func thePaletteFollowsThePreference(choice: String) async throws {
        let child = try Child()
        let running = try await child.running()
        let tinycast = FakeTinycast([running])
        try tinycast.start(["after-killing": .text(choice)])
        let token = UUID()
        try tinycast.act("Kill", on: 0, of: tinycast.list(), token: token)
        try tinycast.expect(.processAction(.terminate, targets: [try #require(running.instance)])) {
            child.end()
            return try outcome(.requested, running)
        }
        switch choice {
        case "Go back to the launcher": try tinycast.expect(.returnToLauncher(action: token, clearQuery: true))
        case "Clear the search": try tinycast.expect(.clearQuery(action: token))
        default: break
        }
        try tinycast.expect(.showHUD("Killed sleep"))
        if choice != "Go back to the launcher" { _ = try tinycast.list() }
    }

    @Test func theSortOrderAndGroupingAreRemembered() async throws {
        let app = "/Applications/Editor.app/Contents"
        let processes: [RunningProcess] = [
            .fixture(10, "\(app)/MacOS/Editor", cpu: 9), .fixture(11, "\(app)/Renderer", memory: 1),
            .fixture(12, "/opt/large", memory: 1 << 30),
        ]
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let tinycast = FakeTinycast(processes)
        try tinycast.start(folder: folder)
        let first = try tinycast.list()
        #expect(first.filter?.groups.flatMap(\.options).map(\.id) == ["cpu", "memory"])
        #expect(first.items.map(\.title) == ["Editor", "large"])
        try tinycast.send(.event(.init(revision: 1, input: .search(text: "", filterID: "memory"))))
        let sorted = try tinycast.list()
        #expect(sorted.items.map(\.title) == ["large", "Editor"])
        try tinycast.act("Turn Off App Grouping", on: 0, of: sorted)
        #expect(try tinycast.list().items.map(\.title) == ["large", "Renderer", "Editor"])

        let again = FakeTinycast(processes)
        try again.start(folder: folder)
        let list = try again.list()
        #expect(list.controls?.initialFilterID == "memory")
        #expect(list.items.map(\.title) == ["large", "Renderer", "Editor"])
        #expect(list.items[0].actions.last?.title == "Turn On App Grouping")
    }

    @Test func theSameSearchDrawsNothingNew() async throws {
        let tinycast = FakeTinycast([.fixture(10, "/opt/tool")])
        try tinycast.start()
        let list = try tinycast.list()
        try tinycast.send(.event(.init(revision: 1, input: .search(text: "", filterID: "cpu"))))
        try tinycast.act("Copy Path", on: 0, of: list)
        try tinycast.expect(.copy(text: "/opt/tool"))
        try tinycast.expect(.closePalette)
        try tinycast.expect(.showHUD("Copied the path"))
    }

    @Test func refreshesOnItsOwn() async throws {
        let tinycast = FakeTinycast([.fixture(10, "/opt/tool")])
        try tinycast.start(["refresh": .text("1 second")])
        _ = try tinycast.list()
        let start = ContinuousClock.now
        _ = try tinycast.list()
        #expect((0.8...3).contains((ContinuousClock.now - start) / .seconds(1)))
    }

    @Test func aFailureOffersAnotherTry() async throws {
        let tinycast = FakeTinycast(nil)
        try tinycast.start()
        let list = try tinycast.list()
        #expect(list.items.isEmpty)
        #expect(list.emptyState?.kind == .failure)
        let action = try #require(list.emptyState?.action)
        try tinycast.send(.event(.init(revision: 1, input: .action(action.id))))
        #expect(try tinycast.list().emptyState?.kind == .failure)
    }

    @Test func theManifestIsValid() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let manifest = try ExtensionManifest.validated(from: Data(contentsOf: root.appending(path: "extension.json")))
        #expect(manifest.id == "kill-process")
        let symbol = try #require(manifest.icon.symbol)
        #expect(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil)
    }
}

private func outcome(
    _ outcome: ExtensionWire.ProcessActionResult.Outcome, _ process: RunningProcess
) throws -> ExtensionWire.Value? {
    let instance = ExtensionWire.ProcessInstance(
        pid: process.pid, startedAtMicroseconds: process.started ?? 0, auditIdentity: Data())
    return try outcomes(outcome, [instance])
}

private func outcomes(
    _ outcome: ExtensionWire.ProcessActionResult.Outcome, _ targets: [ExtensionWire.ProcessInstance]
) throws -> ExtensionWire.Value? {
    let results = targets.map { ExtensionWire.ProcessActionResult(instance: $0, outcome: outcome) }
    return .text(String(decoding: try JSONEncoder().encode(results), as: UTF8.self))
}

extension RunningProcess {
    fileprivate static func fixture(
        _ pid: Int32, _ path: String, cpu: Double = 0, memory: UInt64 = 0, started: UInt64? = 7
    ) -> RunningProcess {
        RunningProcess(pid: pid, parent: 1, cpu: cpu, memory: memory, path: path, started: started)
    }
}

extension ExtensionUI.List {
    fileprivate var items: [Item] { sections.flatMap(\.items) }
}

/// Tinycast's end of the pipe, with an extension running at the other.
private final class FakeTinycast: Sendable {
    private let toExtension = Pipe()
    private let fromExtension = Pipe()
    private let running: Task<Void, Never>

    /// `nil` stands for a list that can't be read.
    init(_ processes: [RunningProcess]?) {
        let pipe = Tinycast(
            input: toExtension.fileHandleForReading, output: fromExtension.fileHandleForWriting)
        running = Task {
            await ProcessList.run(on: pipe) {
                guard let processes else { throw CocoaError(.executableNotLoadable) }
                return processes
            }
        }
    }

    deinit { running.cancel() }

    func start(_ preferences: [String: ExtensionWire.Value] = [:], folder: URL? = nil) throws {
        let preferences = ["refresh": .text("Never")].merging(preferences) { $1 }
        try send(
            .start(
                .init(
                    api: .current, command: "index", reason: .user, preferences: preferences,
                    dataFolder: folder ?? URL(filePath: "/nonexistent"), locale: "en-US", appearance: .dark)))
    }

    func send(_ message: ExtensionWire.ToExtension) throws {
        try PipeFraming.write(
            message, to: toExtension.fileHandleForWriting, maximum: ExtensionWire.maximumFrameBytes)
    }

    func act(_ title: String, on item: Int, of list: ExtensionUI.List, token: UUID? = nil) throws {
        let items = list.sections.flatMap(\.items)
        let action = try #require(items[item].actions.first { $0.title == title }, "No action \(title)")
        try send(.event(.init(revision: 1, input: .action(action.id), actionToken: token)))
    }

    func reload() throws -> ExtensionUI.List {
        try send(.event(.init(revision: 1, input: .action("reload"))))
        return try list()
    }

    /// Fails after five seconds instead of waiting forever.
    func receive() throws -> ExtensionWire.ToMainApp {
        let handle = fromExtension.fileHandleForReading
        var ready = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        try #require(poll(&ready, 1, 5000) == 1, "Nothing arrived in 5 seconds")
        return try #require(
            try PipeFraming.read(
                ExtensionWire.ToMainApp.self, from: handle, maximum: ExtensionWire.maximumFrameBytes))
    }

    func list() throws -> ExtensionUI.List {
        let message = try receive()
        guard case .render(let render) = message, case .list(let list) = render.ui else {
            Issue.record("Expected a list, got \(message)")
            throw CocoaError(.coderReadCorrupt)
        }
        return list
    }

    func expect(
        _ call: ExtensionWire.HostCall, reply: () throws -> ExtensionWire.Value? = { nil }
    ) throws {
        let message = try receive()
        guard case .request(let request) = message else {
            Issue.record("Expected \(call), got \(message)")
            throw CocoaError(.coderReadCorrupt)
        }
        #expect(request.call == call)
        try self.reply(to: request, reply())
    }

    func reply(to request: ExtensionWire.Request, _ value: ExtensionWire.Value?) throws {
        try send(.reply(.init(id: request.id, result: .success(value))))
    }
}
