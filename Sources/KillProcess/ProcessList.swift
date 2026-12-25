import Foundation

/// The screen of the Kill Process command.
actor ProcessList {
    typealias Sample = @Sendable () async throws -> [RunningProcess]

    private enum Verb: String {
        case kill, forceKill, restart, forceRestart, killAll, forceKillAll, copyPath, reload, toggleGrouping
    }

    private struct Saved: Codable {
        var sort = Row.Sort.cpu
        var grouped = true
    }

    /// Tinycast accepts no more in one `processAction`.
    private static let maximumTargets = 8

    private let tinycast: Tinycast
    private let preferences: [String: ExtensionWire.Value]
    private let file: URL
    private let sample: Sample
    private var saved: Saved
    private var processes: [RunningProcess] = []
    private var rows: [Row] = []
    private var failure: String?

    private init(_ start: ExtensionWire.Start, on tinycast: Tinycast, sample: @escaping Sample) {
        self.tinycast = tinycast
        self.sample = sample
        preferences = start.preferences
        file = start.dataFolder.appending(path: "list.json")
        saved = (try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))) ?? Saved()
    }

    /// Runs until Tinycast says stop. An action that came before the stop still completes.
    static func run(on tinycast: Tinycast, sample: @escaping Sample) async {
        var list: ProcessList?
        var refreshing: Task<Void, Never>?
        for await message in tinycast.messages {
            switch message {
            case .start(let start):
                let started = ProcessList(start, on: tinycast, sample: sample)
                refreshing = Task { await started.keepRefreshing() }
                list = started
            case .event(let event): await list?.handle(event)
            case .stop: refreshing?.cancel()
            case .screen, .reply: break
            }
            if case .stop = message { return }
        }
    }

    // MARK: - Showing

    private func keepRefreshing() async {
        let seconds = text("refresh").split(separator: " ").first.flatMap { Double($0) }
        repeat {
            await refresh()
            guard let seconds else { return }
            try? await Task.sleep(for: .seconds(seconds))
        } while !Task.isCancelled
    }

    private func refresh() async {
        do {
            processes = try await sample()
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        render()
    }

    private func render() {
        rows = Row.all(
            of: processes, grouped: saved.grouped, sort: saved.sort, appsFirst: isOn("apps-first"))
        let namesakes = Dictionary(processes.filter { $0.started != nil }.map { ($0.name, 1) }, uniquingKeysWith: +)
        tinycast.render(
            ExtensionUI.List(
                sections: [
                    .init(
                        title: "Processes", subtitle: "\(rows.count) running",
                        items: rows.map { item($0, namesakes: namesakes[$0.main.name] ?? 0) })
                ],
                searchPlaceholder: "Filter by name",
                filter: .init(
                    title: "Sort By",
                    options: [.init(id: "cpu", title: "CPU Usage"), .init(id: "memory", title: "Memory Usage")]),
                emptyState: failure.map {
                    .init(
                        kind: .failure, title: "Couldn't Read the Processes", message: $0,
                        action: action(.reload, "Reload", "arrow.clockwise"))
                },
                controls: .init(initialFilterID: saved.sort.rawValue)))
    }

    private func item(_ row: Row, namesakes: Int) -> ExtensionUI.List.Item {
        let main = row.main
        var details: [String] = []
        if row.members.count > 1 { details.append("\(row.members.count) processes") }
        if isOn("show-pids") { details.append("\(main.pid)") }
        if isOn("show-paths") { details.append(main.path) }

        // The names in a group keep its helpers findable.
        var keywords = Set(row.members.map(\.name)).subtracting([row.title]).sorted()
        if isOn("search-pids") { keywords += row.members.map { "\($0.pid)" } }
        if isOn("search-paths") { keywords.append(main.path) }

        let file = (row.isApp ? main.bundle : nil) ?? main.path
        return .init(
            id: row.id, title: row.title,
            subtitle: details.isEmpty ? nil : details.joined(separator: " - "),
            image: file.hasPrefix("/") ? .init(.fileIcon(file)) : .symbol("terminal"),
            accessories: [
                .text(row.cpu.formatted(.number.precision(.fractionLength(1)).locale(Self.locale)) + "%"),
                .text(row.memory.formatted(.byteCount(style: .memory).locale(Self.locale))),
            ],
            keywords: keywords.isEmpty ? nil : keywords,
            actions: actions(for: row, namesakes: namesakes))
    }

    private func actions(for row: Row, namesakes: Int) -> [ExtensionUI.Action] {
        var actions: [ExtensionUI.Action] = []
        if row.main.started != nil {
            actions += [
                action(.kill, "Kill", "xmark.circle", row: row),
                action(.forceKill, "Force Kill", "xmark.circle", row: row, "f", [.command]),
            ]
            if row.isApp {
                actions += [
                    action(.restart, "Restart", "arrow.counterclockwise", row: row, "r", [.option, .command]),
                    action(
                        .forceRestart, "Force Restart", "arrow.counterclockwise", row: row, "r",
                        [.option, .shift, .command]),
                ]
            }
            if namesakes > 1 {
                let all = "Kill All \(namesakes) \(row.main.name) Processes"
                actions += [
                    action(.killAll, all, "xmark.circle.fill", row: row),
                    action(.forceKillAll, "Force \(all)", "xmark.circle.fill", row: row),
                ]
            }
        }
        return actions + [
            action(.copyPath, "Copy Path", "doc.on.doc", row: row, "c", [.shift, .command]),
            action(.reload, "Reload", "arrow.clockwise", "r", [.command]),
            action(
                .toggleGrouping, "Turn \(saved.grouped ? "Off" : "On") App Grouping", "square.stack", "g",
                [.command]),
        ]
    }

    private func action(
        _ verb: Verb, _ title: String, _ symbol: String, row: Row? = nil, _ key: String? = nil,
        _ modifiers: [ExtensionUI.Shortcut.Modifier] = []
    ) -> ExtensionUI.Action {
        let endsProcesses = ![.copyPath, .reload, .toggleGrouping].contains(verb)
        return .init(
            id: row.map { "\(verb.rawValue) \($0.id)" } ?? verb.rawValue, title: title,
            image: .symbol(symbol), shortcut: key.map { .init(key: $0, modifiers: modifiers) },
            role: endsProcesses ? .destructive : nil)
    }

    // MARK: - Acting

    private func handle(_ event: ExtensionWire.Event) async {
        switch event.input {
        case .search(_, let filter):
            guard let sort = filter.flatMap(Row.Sort.init), sort != saved.sort else { return }
            saved.sort = sort
            save()
            render()
        case .action(let id):
            let parts = id.split(separator: " ", maxSplits: 1).map(String.init)
            guard let verb = parts.first.flatMap(Verb.init) else { return }
            do {
                try await perform(verb, on: rows.first { $0.id == parts.last }, token: event.actionToken)
            } catch ExtensionWire.HostCallError.failure(let message) {
                _ = try? await tinycast.call(.showHUD(message))
            } catch {}
        default: break
        }
    }

    private func perform(_ verb: Verb, on row: Row?, token: UUID?) async throws {
        switch verb {
        case .reload: return await refresh()
        case .toggleGrouping:
            saved.grouped.toggle()
            save()
            return render()
        default: break
        }
        guard let row else {
            try await tinycast.call(.showHUD("That process has already exited."))
            return
        }
        switch verb {
        case .kill: try await end([row.main], .terminate, of: row, token)
        case .forceKill: try await end([row.main], .forceTerminate, of: row, token)
        case .killAll: try await end(namesakes(of: row), .terminate, of: row, token)
        case .forceKillAll: try await end(namesakes(of: row), .forceTerminate, of: row, token)
        case .restart: try await restart(row, .restart, token)
        case .forceRestart: try await restart(row, .forceRestart, token)
        case .copyPath:
            try await tinycast.call(.copy(text: row.main.path))
            try await tinycast.call(.closePalette)
            try await tinycast.call(.showHUD("Copied the path"))
        case .reload, .toggleGrouping: break
        }
    }

    private func namesakes(of row: Row) -> [RunningProcess] {
        processes.filter { $0.name == row.main.name && $0.started != nil }
    }

    private func end(
        _ targets: [RunningProcess], _ action: ExtensionWire.ProcessAction, of row: Row, _ token: UUID?
    ) async throws {
        var ended: [RunningProcess] = []
        var refusal: ExtensionWire.ProcessActionResult.Outcome? = .stale
        for start in stride(from: 0, to: targets.count, by: Self.maximumTargets) {
            let chunk = targets[start..<min(start + Self.maximumTargets, targets.count)]
            let instances = chunk.compactMap(\.instance)
            guard !instances.isEmpty else { continue }
            guard let results = try await request(action, instances) else {
                refusal = nil
                break
            }
            ended += chunk.filter { process in
                results.contains { $0.instance.pid == process.pid && $0.outcome == .requested }
            }
            refusal = results.first { $0.outcome != .requested }?.outcome
        }
        guard !ended.isEmpty else {
            let subject = targets.count > 1 ? "\(row.main.name) processes" : row.title
            if let refusal { try await tinycast.call(.showHUD(explain(refusal, subject))) }
            return
        }
        let staysOpen = try await leave(token)
        let watched = targets.count > 1 ? ended : row.members
        let left = await survivors(of: watched)
        try await tinycast.call(
            .showHUD(
                targets.count > 1
                    ? report(ended.count - left.count, of: targets.count, row.main.name)
                    : report(row, left, action)))
        if staysOpen { await refresh() }
    }

    private func report(_ count: Int, of total: Int, _ name: String) -> String {
        count == total ? "Killed \(total) \(name) processes" : "Killed \(count) of \(total) \(name) processes."
    }

    private func report(_ row: Row, _ left: [RunningProcess], _ action: ExtensionWire.ProcessAction) -> String {
        if left.contains(row.main) {
            return "\(row.title) is still running." + (action == .terminate ? " Force Kill ends it." : "")
        }
        return left.isEmpty
            ? "Killed \(row.title)" : "Killed \(row.title), but \(left.count) of its processes are still running."
    }

    private func restart(_ row: Row, _ action: ExtensionWire.ProcessAction, _ token: UUID?) async throws {
        guard let instance = row.main.instance else {
            try await tinycast.call(.showHUD(explain(.stale, row.title)))
            return
        }
        guard let outcome = try await request(action, [instance])?.first?.outcome else { return }
        let staysOpen = outcome == .restarted ? try await leave(token) : false
        try await tinycast.call(.showHUD(explain(outcome, row.title)))
        if staysOpen { await refresh() }
    }

    /// Tinycast asks the user first. Nil means they declined.
    private func request(
        _ action: ExtensionWire.ProcessAction, _ targets: [ExtensionWire.ProcessInstance]
    ) async throws -> [ExtensionWire.ProcessActionResult]? {
        guard case .text(let json)? = try await tinycast.call(.processAction(action, targets: targets)) else {
            return nil
        }
        return try JSONDecoder().decode([ExtensionWire.ProcessActionResult].self, from: Data(json.utf8))
    }

    /// SIGTERM is a request that a process can ignore, so this looks for up to two seconds.
    private func survivors(of ended: [RunningProcess]) async -> [RunningProcess] {
        var left = ended.filter(\.isRunning)
        for _ in 0..<20 where !left.isEmpty {
            try? await Task.sleep(for: .milliseconds(100))
            left.removeAll { !$0.isRunning }
        }
        return left
    }

    /// Returns whether the list is still on screen.
    private func leave(_ token: UUID?) async throws -> Bool {
        switch text("after-killing") {
        case "Go back to the launcher":
            guard let token else { return true }
            try await tinycast.call(.returnToLauncher(action: token, clearQuery: true))
            return false
        case "Clear the search":
            if let token { try await tinycast.call(.clearQuery(action: token)) }
            return true
        case "Keep the search": return true
        default:
            try await tinycast.call(.closePalette)
            return false
        }
    }

    private func explain(_ outcome: ExtensionWire.ProcessActionResult.Outcome, _ subject: String) -> String {
        switch outcome {
        case .requested: "Killed \(subject)"
        case .restarted: "Restarted \(subject)"
        case .stale: "\(subject) has already exited."
        case .protected: "Tinycast doesn't end system processes such as \(subject)."
        case .unsupported: "Tinycast can't do this to \(subject)."
        case .denied: "macOS didn't allow ending \(subject)."
        case .timedOut: "\(subject) didn't quit, so it wasn't restarted."
        case .launchFailed: "\(subject) quit, but didn't open again."
        }
    }

    // MARK: - Settings

    /// The interface is English, so its numbers are too.
    private static let locale = Locale(identifier: "en_US")

    private func text(_ preference: String) -> String {
        if case .text(let text)? = preferences[preference] { text } else { "" }
    }

    private func isOn(_ preference: String) -> Bool { preferences[preference] == .bool(true) }

    private func save() {
        try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }
}
