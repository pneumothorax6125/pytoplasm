import Foundation

/// What went wrong in a cell's last run, read from its outputs, for the help offered under the error.
public struct CellError: Equatable, Sendable {
    /// Python's name for it, such as `NameError`.
    public let name: String
    /// What Python said about it.
    public let message: String

    /// The last error among a cell's outputs. Nil if there is none, or if the student stopped the code, which is
    /// no mistake.
    public init?(outputs: [JSON]) {
        guard let error = outputs.last(where: { $0["output_type"]?.string == "error" }),
              let name = error["ename"]?.string, !name.isEmpty, name != "KeyboardInterrupt" else { return nil }
        self.name = name
        message = error["evalue"]?.string ?? ""
    }

    /// Such as "NameError: name 'x' is not defined", on one line and not too long.
    public var summary: String {
        let line = message.split(separator: "\n").first.map(String.init) ?? ""
        return String((line.isEmpty ? name : "\(name): \(line)").prefix(200))
    }

    /// The module an import did not find, without what follows a dot: `sklearn` for `sklearn.linear_model`.
    public var missingModule: String? {
        guard name == "ModuleNotFoundError", let found = message.firstMatch(of: #/No module named '([A-Za-z_][A-Za-z0-9_]*)/#) else { return nil }
        return String(found.1)
    }

    /// The package that brings the missing module, by the name pip knows it under. Only for well-known ones: a
    /// module name that is not known may be a slip of the keys, and a package of that name need not be a friendly one.
    public var missingPackage: String? { missingModule.flatMap { Self.packages[$0] } }

    /// Well-known packages by the module they are imported as, where the two names often differ.
    static let packages: [String: String] = [
        "numpy": "numpy", "pandas": "pandas", "matplotlib": "matplotlib", "seaborn": "seaborn", "scipy": "scipy",
        "sklearn": "scikit-learn", "statsmodels": "statsmodels", "sympy": "sympy", "plotly": "plotly", "altair": "altair",
        "bokeh": "bokeh", "polars": "polars", "pyarrow": "pyarrow", "duckdb": "duckdb", "sqlalchemy": "sqlalchemy",
        "sql": "jupysql", "networkx": "networkx", "xarray": "xarray", "numba": "numba", "dask": "dask",
        "torch": "torch", "torchvision": "torchvision", "tensorflow": "tensorflow", "keras": "keras", "jax": "jax",
        "xgboost": "xgboost", "lightgbm": "lightgbm", "transformers": "transformers", "datasets": "datasets",
        "spacy": "spacy", "nltk": "nltk", "gensim": "gensim", "cv2": "opencv-python", "PIL": "pillow",
        "skimage": "scikit-image", "requests": "requests", "bs4": "beautifulsoup4", "lxml": "lxml", "yaml": "pyyaml",
        "tqdm": "tqdm", "ipywidgets": "ipywidgets", "openpyxl": "openpyxl", "geopandas": "geopandas",
        "pymc": "pymc", "gymnasium": "gymnasium", "pytest": "pytest", "black": "black", "ruff": "ruff",
    ]

    /// What the tutor is asked about it.
    public var question: String {
        "This cell failed with `\(summary)`. What does the error mean, and where in my code does it come from? "
            + "Help me find the fix myself before you show it."
    }

    /// What the tutor is asked when it was asked about this error already and the answer did not get there.
    public static let biggerHint = "I still don't see it. Give me a bigger hint about this error, but not the whole fix yet."

    /// What to ask now, after the questions of the conversation so far. The same error asked about again, with
    /// nothing else asked since, is a request for more, not the same words once more.
    public func question(after asked: [String]) -> String {
        let before = asked.reversed().drop { $0 == Self.biggerHint }.first
        return before == question ? Self.biggerHint : question
    }

    /// What the tutor is asked when the check of a practice exercise does not pass yet.
    public static let hintQuestion = "The check for this exercise does not pass yet. Give me a hint, not the solution."
}
