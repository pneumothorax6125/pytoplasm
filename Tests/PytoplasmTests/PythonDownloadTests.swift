import XCTest
@testable import Pytoplasm

final class PythonDownloadTests: XCTestCase {
    func testADownloadIsTakenOnlyWithItsChecksum() {
        let empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        XCTAssertTrue(PythonDownload.matches(Data(), checksum: "\(empty)  uv-aarch64-apple-darwin.tar.gz\n"))
        XCTAssertTrue(PythonDownload.matches(Data(), checksum: empty.uppercased()))
        XCTAssertFalse(PythonDownload.matches(Data("x".utf8), checksum: empty))
        XCTAssertFalse(PythonDownload.matches(Data(), checksum: ""))
        XCTAssertFalse(PythonDownload.matches(Data(), checksum: "Not Found"))
    }
}
