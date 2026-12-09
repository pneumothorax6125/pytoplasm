import Foundation

/// How conversations are kept in a cell's metadata, under `pytoplasm` and `tutor`.
extension Tutor.Conversation {
    init?(_ json: JSON) {
        guard let list = json["exchanges"]?.array, !list.isEmpty else { return nil }
        let exchanges = list.compactMap(Tutor.Exchange.init)
        guard exchanges.count == list.count else { return nil }
        self.init(started: Self.date(json["started"]) ?? exchanges[0].asked, exchanges: exchanges)
        // It becomes an argument of a program, so it may be nothing else.
        session = json["session"]?.string.flatMap(UUID.init(uuidString:))
    }

    /// The last answer is still on its way while `busy`.
    func json(busy: Bool) -> JSON {
        var json: JSON = .dict([
            "started": .string(started.formatted(.iso8601)),
            "exchanges": .array(exchanges.enumerated().map { $1.json(busy: busy && $0 == exchanges.count - 1) }),
        ])
        json["session"] = session.map { .string($0.uuidString.lowercased()) }
        return json
    }

    fileprivate static func date(_ json: JSON?) -> Date? { json?.string.flatMap { try? Date($0, strategy: .iso8601) } }
}

extension Tutor.Exchange {
    init?(_ json: JSON) {
        guard let question = json["question"]?.text, let answer = json["answer"]?.text else { return nil }
        self.init(question: question, code: json["code"]?.text, asked: Tutor.Conversation.date(json["asked"]) ?? .distantPast)
        self.answer = answer
        problem = json["problem"]?.string
        cutOff = json["cutOff"]?.bool ?? false
        wrote = json["wrote"]?.bool ?? false
        made = (json["made"]?.array ?? []).compactMap { item in
            guard let path = item["path"]?.string, let kind = item["kind"]?.string.flatMap(Tutor.Made.Kind.init),
                  // It becomes a place in the notebooks folder, so it may lead nowhere else.
                  path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ part in
                      !part.isEmpty && !part.contains("\\") && !part.allSatisfy { $0 == "." }
                  }) else { return nil }
            return Tutor.Made(path: path, kind: kind)
        }
    }

    func json(busy: Bool) -> JSON {
        var json: JSON = .dict([
            "question": .string(question), "answer": .string(answer), "asked": .string(asked.formatted(.iso8601)),
            "code": code.map { .string($0) } ?? .null,
            "problem": (busy ? "The answer was interrupted." : problem).map { .string($0) } ?? .null,
            "cutOff": .bool(cutOff), "wrote": .bool(wrote),
        ])
        if !made.isEmpty { json["made"] = .array(made.map { .dict(["path": .string($0.path), "kind": .string($0.kind.rawValue)]) }) }
        return json
    }
}

extension JSON {
    /// The tutor's conversations in a notebook's cell.
    /// Also under `jupy`, the app's earlier name.
    var tutorHistory: [JSON] {
        (Self.legacyKeys + [Self.key]).flatMap { key -> [JSON] in
            guard let value = self["metadata"]?[key]?["tutor"] else { return [] }
            return value.array ?? [value]
        }
    }

    mutating func removeTutorHistory() { if !tutorHistory.isEmpty { setTutorHistory([]) } }

    /// Under the app's name, and gone from the earlier ones.
    mutating func setTutorHistory(_ list: [JSON]) {
        var metadata = self["metadata"] ?? .dict([:])
        for key in [Self.key] + Self.legacyKeys {
            var own = metadata[key] ?? .dict([:])
            own["tutor"] = key == Self.key && !list.isEmpty ? .array(list) : nil
            metadata[key] = own.members?.isEmpty == true ? nil : own
        }
        self["metadata"] = metadata
    }

    /// The app was called Jupy.
    private static let key = "pytoplasm", legacyKeys = ["jupy"]
}
