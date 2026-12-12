import AppKit
import XCTest
@testable import Pytoplasm

final class LibraryTests: XCTestCase {
    func testImportsNameTheirLibraries() {
        XCTAssertEqual(Library.imported(by: ["import numpy as np"]), [.numpy])
        XCTAssertEqual(Library.imported(by: ["from sklearn.linear_model import LinearRegression"]), [.scikitLearn])
        XCTAssertEqual(Library.imported(by: ["import matplotlib.pyplot as plt"]), [.matplotlib], "A submodule")
        XCTAssertEqual(Library.imported(by: ["import torch, torch.nn as nn, pandas"]), [.pytorch, .pandas], "Several in one line")
        XCTAssertEqual(Library.imported(by: ["import cv2"]), [.opencv], "Imported by another name than its own")
        XCTAssertEqual(Library.imported(by: ["from google.colab import drive"]), [.colab])
    }

    func testOneLibraryKnownByEachOfItsPackages() {
        XCTAssertEqual(Library.imported(by: ["from transformers import pipeline\nimport datasets"]), [.huggingface])
        XCTAssertEqual(Library.imported(by: ["import pytorch_lightning as pl"]), [.lightning])
        XCTAssertEqual(Library.imported(by: ["from IPython.display import display"]), [.jupyter])
        XCTAssertEqual(Library.imported(by: ["import gym"]), [.gymnasium], "Its earlier name")
        XCTAssertEqual(Library.imported(by: ["import statsmodels.api as sm", "import jax.numpy as jnp", "import pymc as pm"]),
                       [.statsmodels, .jax, .pymc])
        XCTAssertEqual(Library.imported(by: ["from torch_geometric.data import Data"]), [.pyg],
                       "Its own package, not PyTorch's")
    }

    func testInTheOrderTheNotebookFirstImportsThem() {
        let cells = ["import pandas as pd\nimport numpy as np", "import numpy\nfrom scipy import stats"]
        XCTAssertEqual(Library.imported(by: cells), [.pandas, .numpy, .scipy])
    }

    @MainActor func testATypedLetterRescansOnlyItsOwnCell() {
        let ids = (0..<3).map { _ in UUID() }
        var cells = [(ids[0], "import pandas as pd"), (ids[1], "import numpy as np"), (ids[2], "x = 1")]
        let scanner = ImportScanner()
        XCTAssertEqual(scanner.libraries(in: cells), [.pandas, .numpy])
        XCTAssertEqual(scanner.scans, 3)
        cells[2].1 = "import scipy"
        XCTAssertEqual(scanner.libraries(in: cells), [.pandas, .numpy, .scipy])
        XCTAssertEqual(scanner.scans, 4, "The other cells are as they were")
        cells.removeFirst()
        XCTAssertEqual(scanner.libraries(in: cells), [.numpy, .scipy])
        XCTAssertEqual(scanner.scans, 4, "A deleted cell takes its imports away without a scan")
    }

    func testANewLibraryComesAfterTheOnesAlreadyShown() {
        XCTAssertEqual(Library.arrange([.numpy], now: [.pandas, .numpy]), [.numpy, .pandas],
                       "pandas imported in a cell above numpy's")
        XCTAssertEqual(Library.arrange([.numpy, .pandas, .scipy], now: [.scipy, .numpy]), [.numpy, .scipy],
                       "One whose import is deleted goes, and the rest keep their order")
        XCTAssertEqual(Library.arrange([], now: [.pandas, .numpy]), [.pandas, .numpy], "Opened: as the notebook has them")
    }

    func testOnlyRealImportStatements() {
        XCTAssertEqual(Library.imported(by: ["# import numpy"]), [], "A comment")
        XCTAssertEqual(Library.imported(by: ["print('import numpy')"]), [], "In a string")
        XCTAssertEqual(Library.imported(by: ["import numpyx", "import nump"]), [], "Half typed, or another module")
        XCTAssertEqual(Library.imported(by: ["from . import pandas"]), [], "A relative import is the student's own")
        XCTAssertEqual(Library.imported(by: ["import os, sys, json"]), [], "No logo for the standard library")
    }

    func testImportsInsideBlocksAndAfterSemicolons() {
        XCTAssertEqual(Library.imported(by: ["try:\n    import polars as pl\nexcept ImportError:\n    pass"]), [.polars])
        XCTAssertEqual(Library.imported(by: ["x = 1; import seaborn as sns"]), [.seaborn])
    }

    /// Whether ink touches each edge of the image, drawn `pixels` wide at most.
    private func inkAtEdges(_ image: NSImage, pixels: Int = 64) -> [Bool] {
        let scale = CGFloat(pixels) / max(image.size.width, image.size.height)
        let width = max(1, Int(image.size.width * scale)), height = max(1, Int(image.size.height * scale))
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        func ink(_ x: Int, _ y: Int) -> Bool { (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.02 }
        // Within a pixel of the edge: a round logo only grazes it, with a sliver of a pixel.
        func row(_ y: Int) -> Bool { (0..<width).contains { ink($0, y) } }
        func column(_ x: Int) -> Bool { (0..<height).contains { ink(x, $0) } }
        return [row(0) || row(1), row(height - 1) || row(height - 2),
                column(0) || column(1), column(width - 1) || column(width - 2)]
    }

    func testLogosAreCroppedToWhatTheyDraw() {
        for library in Library.allCases {
            for dark in [false, true] {
                guard let logo = library.logo(dark: dark) else { continue }
                XCTAssertEqual(inkAtEdges(logo), [true, true, true, true], "\(library), dark \(dark): top, bottom, left, right")
            }
        }
    }

    func testInDarkModeTheColorsTurnWhiteAndTheWhiteDetailsBlack() {
        let keras = ##"<svg><path style="fill:#d00000"/><path style="fill:#fff"/></svg>"##
        XCTAssertEqual(Library.white(keras), ##"<svg fill="#fff"><path style="fill:#fff"/><path style="fill:#000"/></svg>"##)
        let flask = ##"<svg><path fill="#010101"/><stop stop-color="#0075FF"/><path fill="url(#paint0)"/></svg>"##
        XCTAssertEqual(Library.white(flask),
                       ##"<svg fill="#fff"><path fill="#fff"/><stop stop-color="#fff"/><path fill="url(#paint0)"/></svg>"##,
                       "Gradients too, and a reference to one stays")
        XCTAssertEqual(Library.white(##"<svg><path fill="#010101"/><path fill="#F89939"/></svg>"##, as: ["010101": "#000"]),
                       ##"<svg fill="#fff"><path fill="#000"/><path fill="#fff"/></svg>"##,
                       "A dark color named as a detail, like scikit-learn's text on its blob")
        XCTAssertEqual(Library.white(##"<svg><path fill="#fff"/><path fill="#11557c"/></svg>"##, as: ["fff": "none"]),
                       ##"<svg fill="#fff"><path fill="none"/><path fill="#fff"/></svg>"##,
                       "A white background left out, like matplotlib's disc: black, it would be a hole")
        XCTAssertEqual(Library.white(##"<svg fill="none"><path/></svg>"##), ##"<svg fill="none"><path/></svg>"##,
                       "A root with a fill of its own keeps it: two would make the file unreadable")
    }

    func testEveryLogoInDarkModeIsOnlyWhiteAndBlack() {
        for library in Library.allCases {
            guard let svg = library.svg else { XCTFail("\(library)"); continue }
            let colors = Set(Library.white(svg).matches(of: #/(?:fill|stroke|stop-color|color)\s*[=:]\s*"?(#[0-9a-fA-F]+)/#)
                .map { String($0.1) })
            XCTAssertTrue(colors.isSubset(of: ["#fff", "#000"]), "\(library): \(colors)")
            if library == .matplotlib {
                XCTAssertFalse(library.svg.map { Library.white($0, as: library.darkMode) }?.contains(##"fill="#000""##) ?? true,
                               "matplotlib's white disc is left out, not drawn black")
            }
        }
    }

    func testLogosTakeTheSameAreaWhateverTheirShape() {
        let square = Library.size(aspect: 1, area: 24), wide = Library.size(aspect: 4, area: 24)
        XCTAssertEqual(square.width, 24, accuracy: 0.01)
        XCTAssertEqual(square.height, 24, accuracy: 0.01)
        XCTAssertEqual(wide.width * wide.height, 24 * 24, accuracy: 0.01)
        XCTAssertEqual(wide.width / wide.height, 4, accuracy: 0.01)
        let tall = Library.size(aspect: 0.25, area: 24)
        XCTAssertEqual(tall.width * tall.height, 24 * 24, accuracy: 0.01)
    }

    func testEveryLibraryHasItsLogo() {
        for library in Library.allCases {
            for dark in [false, true] {
                let logo = library.logo(dark: dark)
                XCTAssertNotNil(logo, "\(library), dark \(dark)")
                XCTAssertGreaterThan(logo?.size.width ?? 0, 0, "\(library), dark \(dark)")
            }
        }
    }
}
