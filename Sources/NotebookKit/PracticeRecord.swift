import Foundation

/// How the student's practice went lately, noted quietly from the check cells of practice notebooks.
///
/// It is not a score card. Only the latest run of each check counts, so a first try that failed leaves no trace once it
/// passes. Topics fade with time, and practice older than `forgotten` is dropped. The tutor sees it only when asked.
public struct PracticeRecord: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        /// Inside the notebooks folder.
        public var notebook: String
        public var topic: String
        public var solved: Int
        public var of: Int
        public var date: Date
    }

    /// The latest run of each check cell, by the notebook and the cell.
    public private(set) var entries: [String: Entry] = [:]

    public init() {}

    /// Practice this old stays open only as something maybe worth a look.
    static let fades: TimeInterval = 21 * 86_400
    /// Practice this old is dropped.
    static let forgotten: TimeInterval = 120 * 86_400

    /// Replaces what was there for the same check.
    mutating func note(_ entry: Entry, as key: String) { entries[key] = entry }

    mutating func forget(before now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.date) < Self.forgotten }
    }

    // MARK: Topics

    public struct Topic: Equatable, Sendable {
        public enum State: Equatable, Sendable {
            /// Tried lately, and not all of it worked out yet.
            case open
            /// A while ago: worth another go, whether it went well or not.
            case refresher
            /// Went well lately. Best left alone for now.
            case fresh
        }

        public let name: String
        public let last: Date
        public let state: State
    }

    /// Open ones first, then the ones for a refresher, then the fresh ones; within each, the latest first.
    public func topics(now: Date) -> [Topic] {
        let recent = entries.values.filter { now.timeIntervalSince($0.date) < Self.forgotten }
        let grouped = Dictionary(grouping: recent) { $0.topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let order: [Topic.State] = [.open, .refresher, .fresh]
        return grouped.values.compactMap { list -> Topic? in
            guard let latest = list.max(by: { $0.date < $1.date }) else { return nil }
            let state: Topic.State = now.timeIntervalSince(latest.date) >= Self.fades ? .refresher
                : list.allSatisfy { $0.solved >= $0.of } ? .fresh : .open
            return Topic(name: latest.topic.trimmingCharacters(in: .whitespacesAndNewlines), last: latest.date, state: state)
        }
        .sorted { (order.firstIndex(of: $0.state)!, $1.last) < (order.firstIndex(of: $1.state)!, $0.last) }
    }

    /// What the tutor is told when it looks. No numbers: it is to choose practice by, not to grade by.
    public func summary(now: Date) -> String {
        let topics = topics(now: now)
        guard !topics.isEmpty else { return "The record has nothing in it yet: the student has not run the checks of a practice notebook lately." }
        func when(_ date: Date) -> String {
            let days = Int(now.timeIntervalSince(date) / 86_400)
            return days == 0 ? "today" : days == 1 ? "yesterday" : days < 14 ? "\(days) days ago" : "\(days / 7) weeks ago"
        }
        func lines(_ state: Topic.State) -> String {
            topics.filter { $0.state == state }.map { "- \($0.name) (\(when($0.last)))" }.joined(separator: "\n")
        }
        let parts: [(String, Topic.State)] = [
            ("Tried lately and still open, which is normal while learning:", .open),
            ("Not practiced for a while, so maybe worth a light refresher:", .refresher),
            ("Went well lately, so best left alone for now:", .fresh),
        ]
        return parts.compactMap { title, state in
            let list = lines(state)
            return list.isEmpty ? nil : "\(title)\n\(list)"
        }.joined(separator: "\n\n")
    }

    // MARK: Check cells

    /// What a check cell's run says, from its outputs: a score its own check prints, such as `5 of 8 correct`,
    /// or else solved when it ran without an error. Nil when the student stopped it, which says nothing.
    public static func outcome(_ outputs: [JSON]) -> (solved: Int, of: Int)? {
        let errors = outputs.filter { $0["output_type"]?.string == "error" }
        if errors.contains(where: { $0["ename"]?.string == "KeyboardInterrupt" }) { return nil }
        let printed = outputs.filter { $0["output_type"]?.string == "stream" }.compactMap { $0["text"]?.text }.joined()
        if let score = printed.matches(of: #/(\d+) of (\d+) correct/#).last, let solved = Int(score.1), let of = Int(score.2), of > 0 {
            return (min(solved, of), of)
        }
        return errors.isEmpty ? (1, 1) : (0, 1)
    }

    // MARK: The file

    /// Hidden in the notebooks folder, so that it is not one more thing in the sidebar.
    public static func url(in root: URL) -> URL {
        root.appendingPathComponent(".pytoplasm", isDirectory: true).appendingPathComponent("Practice Record.json")
    }

    public static func load(in root: URL) -> PracticeRecord {
        guard let data = try? Data(contentsOf: url(in: root)) else { return PracticeRecord() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(PracticeRecord.self, from: data)) ?? PracticeRecord()
    }

    /// Notes one check's run in the record of the notebooks folder `root`.
    static func note(_ entry: Entry, as key: String, in root: URL, now: Date = Date()) throws {
        var record = load(in: root)
        record.note(entry, as: key)
        record.forget(before: now)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = url(in: root)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(record).write(to: url, options: .atomic)
    }

    // MARK: For Claude

    /// The tool by which the tutor looks, only when asked.
    static let tool: JSON = .dict([
        "name": .string("practice_record"),
        "description": .string("Gives the topics the student practiced lately, noted from the checks in their practice notebooks: which are still open, which could use a refresher, and which went well. Use it only when the student asks what to review or practice next, how they are doing, or for practice without naming a topic. Never use it otherwise, and never bring up past results on your own. Getting things wrong while learning is normal: treat open topics as things to try again, not as weaknesses, and never mention scores or failures."),
        "inputSchema": .dict(["type": .string("object"), "additionalProperties": .bool(false), "properties": .dict([:])]),
    ])

    @MainActor static func claudeTool(root: URL) -> ClaudeSession.Tool {
        ClaudeSession.Tool(name: "practice_record", definition: tool) { _ in (load(in: root).summary(now: Date()), false) }
    }
}
