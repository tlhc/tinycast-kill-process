/// One line of the list: a process, or an app with everything that runs from its bundle.
struct Row: Sendable {
    enum Sort: String, Codable, Sendable {
        case cpu, memory
    }

    /// The process that the actions of the row are about.
    let main: RunningProcess
    let members: [RunningProcess]
    let title: String
    let cpu: Double
    let memory: UInt64

    var id: String { "\(main.pid) \(main.started ?? 0)" }
    var isApp: Bool { main.isApp }

    /// `members` must not be empty.
    private init(_ members: [RunningProcess]) {
        let pids = Set(members.map(\.pid))
        main =
            members.first { $0.isApp && $0.name == $0.appName } ?? members.first(where: \.isApp)
            ?? members.first { !pids.contains($0.parent) } ?? members[0]
        self.members = members
        title = main.isApp ? main.appName ?? main.name : main.name
        cpu = members.reduce(0) { $0 + $1.cpu }
        memory = members.reduce(0) { $0 + $1.memory }
    }

    static func all(
        of processes: [RunningProcess], grouped: Bool, sort: Sort, appsFirst: Bool
    ) -> [Row] {
        let groups = Dictionary(grouping: processes) { (grouped ? $0.bundle : nil) ?? "\($0.pid)" }
        // Most processes use no CPU. Without a fixed order for them, each refresh would shuffle the list.
        return groups.values.map(Row.init).map { row in
            let use = (-row.cpu, -Double(row.memory))
            let (first, second) = sort == .cpu ? use : (use.1, use.0)
            return ((appsFirst && row.isApp ? 0 : 1, first, second, row.title, row.main.pid), row)
        }
        .sorted { $0.0 < $1.0 }
        .map(\.1)
    }
}
