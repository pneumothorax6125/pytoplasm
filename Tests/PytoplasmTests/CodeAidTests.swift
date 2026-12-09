import NotebookKit
import XCTest
@testable import Pytoplasm

@MainActor
final class CodeAidTests: XCTestCase {
    private let python = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("notebooks/.venv/bin/python")

    /// A learner writes the code alone until they choose otherwise.
    func testEveryAidIsOffAtFirst() throws {
        let fresh = try XCTUnwrap(UserDefaults(suiteName: "pytoplasm-aids-" + UUID().uuidString))
        XCTAssertEqual(CodeAid.allCases.count, 6)
        for aid in CodeAid.allCases { XCTAssertFalse(fresh.bool(forKey: aid.rawValue), aid.title) }
    }

    func testTabOnlyCompletesWhenSwitchedOn() {
        let key = CodeAid.completion.rawValue, before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        UserDefaults.standard.set(false, forKey: key)
        let view = CellTextView.make()
        view.string = "pri"
        view.setSelectedRange(NSRange(location: 3, length: 0))
        view.insertTab(nil)
        // Indented to the next stop, with no question to Python.
        XCTAssertEqual(view.string, "pri ")
    }

    func testFindsSyntaxErrorsButNotMagics() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: python.path), "No Python environment")
        let wrong = await PythonTool.check("x = 1\nprint(x))", python: python)
        XCTAssertEqual(wrong?.range, NSRange(location: 14, length: 1))
        let fine = await PythonTool.check("%matplotlib inline\n!pip list\nfiles = !ls\nlen?\nawait f()\nx = 1", python: python)
        XCTAssertNil(fine)
        let magic = await PythonTool.check("%%sql\nselect ) from", python: python)
        XCTAssertNil(magic)
    }

    func testPageFollowsTheMacsTextSize() {
        XCTAssertEqual(SystemText.scale(forBodySize: 13, follows: true), 1)
        XCTAssertEqual(SystemText.scale(forBodySize: 17, follows: true), 1.31)
        XCTAssertEqual(SystemText.scale(forBodySize: 11, follows: true), 0.85)
        XCTAssertEqual(SystemText.scale(forBodySize: 17, follows: false), 1)
        XCTAssertEqual(SystemText.scale(forBodySize: 80, follows: true), 2.5)
        XCTAssertEqual(SystemText.scale(forBodySize: 0, follows: true), 1)
        // The steps of the Mac's slider.
        XCTAssertEqual(SystemText.bodySize(forCategory: "DEFAULT"), 13)
        XCTAssertEqual(SystemText.bodySize(forCategory: "xl"), 15)
        XCTAssertEqual(SystemText.bodySize(forCategory: "XXXS"), 9)
        XCTAssertEqual(SystemText.bodySize(forCategory: "XXXL"), 17)
        // A step that is not known is left to the system's fonts.
        XCTAssertNil(SystemText.bodySize(forCategory: "Custom"))
        XCTAssertNil(SystemText.bodySize(forCategory: "Something New"))
        XCTAssertNil(SystemText.bodySize(forCategory: nil))
    }

    /// The app can read the Mac's own setting, and knows the step it is at.
    func testReadsTheMacsTextSizeSetting() throws {
        let category = try XCTUnwrap(SystemText.category(), "the setting could not be read")
        XCTAssertNotNil(SystemText.bodySize(forCategory: category), "unknown step: \(category)")
        SystemText.shared.refresh()
        let size = try XCTUnwrap(SystemText.bodySize(forCategory: category))
        XCTAssertEqual(SystemText.shared.scale, SystemText.scale(forBodySize: size, follows: UserDefaults.standard.object(forKey: SystemText.key) as? Bool ?? true))
    }

    func testPackageNames() {
        for name in ["pandas", "scikit-learn==1.5.0", "jax[cpu]", "numpy>=2"] { XCTAssertTrue(PythonEnvironment.isPackageName(name), name) }
        for name in ["-r reqs.txt", "--index-url=x", "a b", "../x", "git+https://x", ""] { XCTAssertFalse(PythonEnvironment.isPackageName(name), name) }
    }
}
