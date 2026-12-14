import XCTest
@testable import NotebookKit

final class PracticeRecordTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private func days(_ count: Double) -> Date { now.addingTimeInterval(-count * 86_400) }

    private func entry(_ topic: String, solved: Int, of: Int = 1, _ age: Double = 0) -> PracticeRecord.Entry {
        PracticeRecord.Entry(notebook: "Practice/Loops.ipynb", topic: topic, solved: solved, of: of, date: days(age))
    }

    // MARK: Latest wins

    func testAFailFixedLaterLeavesNoTrace() {
        var record = PracticeRecord()
        record.note(entry("list comprehensions", solved: 0, 1), as: "a")
        record.note(entry("list comprehensions", solved: 1), as: "a")
        XCTAssertEqual(record.entries.count, 1)
        XCTAssertEqual(record.topics(now: now).map(\.state), [.fresh])
        XCTAssertFalse(record.summary(now: now).contains("still open"))
    }

    func testAFirstTryThatFailsIsOnlyOpen() {
        var record = PracticeRecord()
        record.note(entry("joins", solved: 0), as: "a")
        XCTAssertEqual(record.topics(now: now).map(\.state), [.open])
    }

    func testOneOpenExerciseLeavesTheTopicOpen() {
        var record = PracticeRecord()
        record.note(entry("joins", solved: 1, 2), as: "a")
        record.note(entry("Joins", solved: 0, 2), as: "b")
        XCTAssertEqual(record.topics(now: now).map(\.state), [.open])
    }

    // MARK: Fading

    func testAnOldStruggleFadesToAMaybe() {
        var record = PracticeRecord()
        record.note(entry("the chain rule", solved: 0, 40), as: "a")
        XCTAssertEqual(record.topics(now: now).map(\.state), [.refresher])
    }

    func testSolvedTopicsComeBackAsARefresherLater() {
        var record = PracticeRecord()
        record.note(entry("dictionaries", solved: 1, 25), as: "a")
        XCTAssertEqual(record.topics(now: now).map(\.state), [.refresher])
    }

    func testVeryOldPracticeIsForgotten() {
        var record = PracticeRecord()
        record.note(entry("recursion", solved: 0, 130), as: "a")
        record.note(entry("sets", solved: 1, 2), as: "b")
        XCTAssertEqual(record.topics(now: now).map(\.name), ["sets"])
        record.forget(before: now)
        XCTAssertEqual(record.entries.keys.sorted(), ["b"])
    }

    func testTheSummaryHasNoScores() {
        var record = PracticeRecord()
        record.note(entry("joins", solved: 3, 8), as: "a")
        let summary = record.summary(now: now)
        XCTAssertTrue(summary.contains("joins"))
        XCTAssertNil(summary.range(of: #"\d+ of \d+|%|score"#, options: .regularExpression))
    }

    func testAnEmptyRecordSaysSo() {
        XCTAssertTrue(PracticeRecord().summary(now: now).contains("nothing"))
    }

    // MARK: Reading a check cell's outputs

    private func stream(_ text: String) -> JSON {
        .dict(["output_type": .string("stream"), "name": .string("stdout"), "text": .string(text)])
    }

    private func error(_ name: String) -> JSON {
        .dict(["output_type": .string("error"), "ename": .string(name), "evalue": .string(""), "traceback": .array([])])
    }

    func testAssertsThatPassAreSolved() {
        XCTAssertEqual(PracticeRecord.outcome([stream("Nice, that works!\n")])?.solved, 1)
    }

    func testAFailedAssertIsNotYetSolved() {
        let outcome = PracticeRecord.outcome([error("AssertionError")])
        XCTAssertEqual(outcome?.solved, 0)
        XCTAssertEqual(outcome?.of, 1)
    }

    func testAMathCheckGivesItsScore() {
        let outcome = PracticeRecord.outcome([stream("1. correct\n2. wrong\n"), stream("5 of 8 correct\n")])
        XCTAssertEqual(outcome?.solved, 5)
        XCTAssertEqual(outcome?.of, 8)
    }

    func testAStoppedRunNotesNothing() {
        XCTAssertNil(PracticeRecord.outcome([error("KeyboardInterrupt")]))
    }

    // MARK: The file

    func testItIsKeptInAHiddenFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pytoplasm-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try PracticeRecord.note(entry("sets", solved: 1), as: "a", in: root, now: now)
        XCTAssertTrue(PracticeRecord.url(in: root).path.contains("/.pytoplasm/"))
        XCTAssertEqual(PracticeRecord.load(in: root).entries["a"]?.topic, "sets")
    }
}
