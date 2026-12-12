import AppKit
import SwiftUI

/// A well-known Python library, known by its logo in the toolbar once the notebook imports it.
/// The logos are in LibraryLogos, from devicon (MIT), Simple Icons (CC0) and the libraries' own repositories.
enum Library: String, CaseIterable {
    case numpy, pandas, scipy, scikitLearn, pytorch, tensorflow, keras, matplotlib, seaborn, plotly, polars,
         sympy, opencv, fastapi, flask, sqlalchemy, colab,
         // Statistics and mathematics.
         statsmodels, pymc, sage, networkx, numba, jax,
         // Machine learning and deep learning.
         lightgbm, huggingface, lightning, onnx, paddle, pyg, optuna, mlflow, wandb, gymnasium, gradio, spacy,
         // Science and data.
         xarray, astropy, qiskit, geopandas, dask, ray, pyarrow, pyspark, duckdb, bokeh, altair, jupyter

    /// The modules it is imported as.
    var modules: [String] {
        switch self {
        case .scikitLearn: ["sklearn"]
        case .pytorch: ["torch"]
        case .opencv: ["cv2"]
        case .colab: ["google.colab"]
        case .huggingface: ["transformers", "datasets", "diffusers", "huggingface_hub", "accelerate", "peft", "tokenizers"]
        case .lightning: ["lightning", "pytorch_lightning"]
        case .onnx: ["onnx", "onnxruntime"]
        case .pyg: ["torch_geometric"]
        case .gymnasium: ["gymnasium", "gym"]
        case .jupyter: ["IPython", "ipywidgets"]
        default: [rawValue]
        }
    }

    var name: String {
        switch self {
        case .numpy: "NumPy"
        case .pandas: "pandas"
        case .scipy: "SciPy"
        case .scikitLearn: "scikit-learn"
        case .pytorch: "PyTorch"
        case .tensorflow: "TensorFlow"
        case .keras: "Keras"
        case .matplotlib: "Matplotlib"
        case .seaborn: "seaborn"
        case .plotly: "Plotly"
        case .polars: "Polars"
        case .sympy: "SymPy"
        case .opencv: "OpenCV"
        case .fastapi: "FastAPI"
        case .flask: "Flask"
        case .sqlalchemy: "SQLAlchemy"
        case .colab: "Google Colab"
        case .statsmodels: "statsmodels"
        case .pymc: "PyMC"
        case .sage: "SageMath"
        case .networkx: "NetworkX"
        case .numba: "Numba"
        case .jax: "JAX"
        case .lightgbm: "LightGBM"
        case .huggingface: "Hugging Face"
        case .lightning: "Lightning"
        case .onnx: "ONNX"
        case .paddle: "PaddlePaddle"
        case .pyg: "PyG"
        case .optuna: "Optuna"
        case .mlflow: "MLflow"
        case .wandb: "Weights & Biases"
        case .gymnasium: "Gymnasium"
        case .gradio: "Gradio"
        case .spacy: "spaCy"
        case .xarray: "Xarray"
        case .astropy: "Astropy"
        case .qiskit: "Qiskit"
        case .geopandas: "GeoPandas"
        case .dask: "Dask"
        case .ray: "Ray"
        case .pyarrow: "Apache Arrow"
        case .pyspark: "Apache Spark"
        case .duckdb: "DuckDB"
        case .bokeh: "Bokeh"
        case .altair: "Vega-Altair"
        case .jupyter: "Jupyter"
        }
    }

    private static let byModule = Dictionary(uniqueKeysWithValues: allCases.flatMap { library in
        library.modules.map { ($0, library) }
    })

    /// The libraries the code imports, in the order it first imports them.
    static func imported(by sources: [String]) -> [Library] {
        var found: [Library] = []
        for source in sources {
            for line in source.split(whereSeparator: \.isNewline) {
                for statement in line.split(separator: ";") {
                    for module in modules(in: statement) {
                        if let library = library(of: module), !found.contains(library) { found.append(library) }
                    }
                }
            }
        }
        return found
    }

    /// The libraries to show now, given those shown before: the ones still imported keep their places,
    /// and new ones are added after them, so that no logo moves when another appears.
    static func arrange(_ shown: [Library], now imported: [Library]) -> [Library] {
        shown.filter(imported.contains) + imported.filter { !shown.contains($0) }
    }

    /// The modules one statement imports: `import a.b as x, c` or `from a.b import y`.
    private static func modules(in statement: Substring) -> [Substring] {
        let words = statement.split(whereSeparator: \.isWhitespace)
        guard let first = words.first else { return [] }
        if first == "from", words.count > 1 { return [words[1]] }
        guard first == "import" else { return [] }
        // Each comma-separated part, without its alias.
        return statement.dropFirst(statement.prefix { $0.isWhitespace }.count + "import".count)
            .split(separator: ",")
            .compactMap { $0.split(whereSeparator: \.isWhitespace).first }
    }

    /// The library a module belongs to: its own name, or that of a package around it.
    private static func library(of module: Substring) -> Library? {
        var parts = module.split(separator: ".", omittingEmptySubsequences: false)
        while !parts.isEmpty {
            if let library = byModule[parts.joined(separator: ".")] { return library }
            parts.removeLast()
        }
        return nil
    }

    /// The size of a logo of the given shape that covers as much as an `area` by `area` square,
    /// so that a wide logo and a square one look the same size.
    static func size(aspect: CGFloat, area: CGFloat) -> CGSize {
        CGSize(width: area * aspect.squareRoot(), height: area / aspect.squareRoot())
    }

    private static let cache = NSCache<NSString, NSImage>()

    /// The file of its logo.
    var svg: String? {
        guard let url = Bundle.module.url(forResource: rawValue, withExtension: "svg", subdirectory: "LibraryLogos")
        else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Its logo, cropped to what it draws: the files leave margins of their own, unlike each other.
    /// In its own colors, or for Dark Mode in white, where many of those colors are too dark to see.
    func logo(dark: Bool = false) -> NSImage? {
        let key = (dark ? rawValue + "-dark" : rawValue) as NSString
        if let image = Self.cache.object(forKey: key) { return image }
        guard var svg else { return nil }
        if dark { svg = Self.white(svg, as: darkMode) }
        guard let source = NSImage(data: Data(svg.utf8)) else { return nil }
        let crop = Self.inked(source) ?? NSRect(origin: .zero, size: source.size)
        // Still drawn from the vector, at whatever size it is shown.
        let image = NSImage(size: crop.size, flipped: false) { _ in
            source.draw(in: NSRect(origin: NSPoint(x: -crop.minX, y: -crop.minY), size: source.size))
            return true
        }
        Self.cache.setObject(image, forKey: key)
        return image
    }

    /// The colors of its logo that Dark Mode paints otherwise than the rule in `white` would.
    /// scikit-learn's "learn" is a dark detail written across its orange blob, so it stays black.
    /// matplotlib's white disc is a background, not a detail: black, it would be a hole, so it is left out.
    /// Colors are given in lowercase, as the file writes them.
    var darkMode: [String: String] {
        switch self {
        case .scikitLearn: ["010101": "#000"]
        case .matplotlib: ["fff": "none"]
        // Its eyes and mouth, dark on the yellow face.
        case .huggingface: ["32343d": "#000"]
        // The yellow bill and eye on the black disc.
        case .duckdb: ["fff100": "#000"]
        default: [:]
        }
    }

    /// The logo in white: every color it paints becomes white, but the near-white ones become black,
    /// because they are details drawn on the colors, like the K on Keras's red square.
    /// `exceptions` paints some colors, given in lowercase hex without the #, otherwise.
    static func white(_ svg: String, as exceptions: [String: String] = [:]) -> String {
        let color = #/(?<name>fill|stroke|stop-color|color)(?<sep>\s*[=:]\s*"?)#(?<hex>[0-9a-fA-F]{6}|[0-9a-fA-F]{3})\b/#
        var svg = svg.replacing(color) { match in
            let hex = String(match.hex)
            let paint = exceptions[hex.lowercased()] ?? (isLight(hex) ? "#000" : "#fff")
            return "\(match.name)\(match.sep)\(paint)"
        }
        // Shapes that name no fill are black: make them white too, by inheriting it from the root,
        // unless the root names a fill of its own (a second one would make the file unreadable).
        if let root = svg.firstMatch(of: #/<svg\b[^>]*>/#), !root.output.contains(#/\sfill\s*=/#) {
            svg.replaceSubrange(root.range, with: "<svg fill=\"#fff\"" + root.output.dropFirst(4))
        }
        return svg
    }

    private static func isLight(_ hex: String) -> Bool {
        let digits = hex.count == 3 ? hex.map { "\($0)\($0)" }.joined() : hex
        guard let value = UInt32(digits, radix: 16) else { return false }
        let red = Double(value >> 16 & 0xff), green = Double(value >> 8 & 0xff), blue = Double(value & 0xff)
        return (0.299 * red + 0.587 * green + 0.114 * blue) / 255 > 0.9
    }

    /// The part of the image that has ink, in its own points.
    private static func inked(_ image: NSImage) -> NSRect? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = 512 / max(size.width, size.height)
        let width = Int((size.width * scale).rounded(.up)), height = Int((size.height * scale).rounded(.up))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: width * 4, bitsPerPixel: 32),
              let data = rep.bitmapData else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()

        // Rows from the top. Faint pixels are the edges of shapes, not shapes.
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where data[(y * width + x) * 4 + 3] > 4 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top else { return nil }
        return NSRect(x: CGFloat(left) / scale, y: CGFloat(height - 1 - bottom) / scale,
                      width: CGFloat(right - left + 1) / scale, height: CGFloat(bottom - top + 1) / scale)
    }
}

/// The libraries a notebook's cells import. Each cell's are kept with its source,
/// so that a typed letter reads that cell again and not the whole notebook.
@MainActor final class ImportScanner {
    private var known: [UUID: (source: String, libraries: [Library])] = [:]
    /// How many cells it has read, for the tests.
    private(set) var scans = 0

    func libraries(in cells: [(UUID, String)]) -> [Library] {
        var found: [Library] = [], now: [UUID: (source: String, libraries: [Library])] = [:]
        for (id, source) in cells {
            let entry: (source: String, libraries: [Library])
            if let old = known[id], old.source == source {
                entry = old
            } else {
                entry = (source, Library.imported(by: [source]))
                scans += 1
            }
            now[id] = entry
            for library in entry.libraries where !found.contains(library) { found.append(library) }
        }
        known = now
        return found
    }
}

/// The logos of the libraries the notebook imports, which appear as their imports are written.
struct LibraryLogos: View {
    let libraries: [Library]
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            ForEach(libraries, id: \.self) { library in
                if let logo = library.logo(dark: colorScheme == .dark) {
                    let aspect = logo.size.width / logo.size.height
                    let size = Library.size(aspect: aspect, area: 17)
                    // No taller than the name and state beside them.
                    let height = min(size.height, 20)
                    Image(nsImage: logo)
                        .resizable().interpolation(.high)
                        .frame(width: height * aspect, height: height)
                        .help(library.name)
                        .accessibilityLabel(library.name)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
        }
        .animation(.snappy(duration: 0.25), value: libraries)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Imported libraries")
    }
}
