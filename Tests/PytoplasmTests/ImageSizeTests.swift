import AppKit
import ImageIO
import XCTest
@testable import NotebookKit
@testable import Pytoplasm

/// Images are as large as in JupyterLab, whatever dots per inch they were saved with.
@MainActor
final class ImageSizeTests: XCTestCase {
    /// 200 × 100 pixels, saved at 144 dots per inch as matplotlib does for a Retina plot.
    private func png() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testImagesTakeTheSizeTheKernelGives() throws {
        let png = try png()
        XCTAssertEqual(outputImage(png, width: 100)?.size, CGSize(width: 100, height: 50))
        XCTAssertEqual(outputImage(png, width: nil)?.size, CGSize(width: 200, height: 100))
        XCTAssertNil(outputImage(Data("no".utf8), width: 100))

        let output = CellOutput(.dict([
            "output_type": .string("display_data"),
            "data": .dict(["image/png": .string(png.base64EncodedString())]),
            "metadata": .dict(["image/png": .dict(["width": .number("100"), "height": .number("50")])]),
        ]))
        guard case .image(_, let width) = output.shown else { return XCTFail("not an image") }
        XCTAssertEqual(width, 100)
    }

    /// A notebook opens with many plots: they are decoded away from the main thread, and only their pixels are kept.
    func testPlotsDecodeOffTheMainThread() async throws {
        let png = try png()
        nonisolated(unsafe) var onMain: Bool?
        decodingImage = { onMain = Thread.isMainThread }
        defer { decodingImage = nil }
        let loaded = await OutputPicture.load(png.base64EncodedString(), base64: true, width: 100)
        let picture = try XCTUnwrap(loaded)
        XCTAssertEqual(onMain, false)
        XCTAssertEqual(picture.image.size, CGSize(width: 100, height: 50))
        XCTAssertEqual(picture.kind, "png")
        XCTAssertFalse(Mirror(reflecting: picture).children.contains { $0.value is Data }, "the file is not kept beside the pixels")
        XCTAssertEqual(picture.image.representations.first?.pixelsWide, 200)
    }
}
