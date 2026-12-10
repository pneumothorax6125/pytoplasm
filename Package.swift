// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Pytoplasm",
    platforms: [.macOS("27.0")],
    dependencies: [
        // Draws LaTeX math natively, with no web view.
        .package(url: "https://github.com/mgriebling/SwiftMath.git", from: "1.7.0"),
    ],
    targets: [
        // Runs the Jupyter server.
        .target(name: "ShellCore"),
        .testTarget(name: "ShellCoreTests", dependencies: ["ShellCore"]),
        // Notebooks, kernels and the tutor. pytoplasm-tutor is a Claude Code plugin: the tutor's skills.
        .target(name: "NotebookKit", dependencies: ["ShellCore"], resources: [.copy("pytoplasm-tutor")]),
        // The app.
        // LibraryLogos: the logos of the libraries a notebook imports, shown in its toolbar.
        .executableTarget(name: "Pytoplasm", dependencies: ["NotebookKit", "ShellCore", "SwiftMath"],
                          resources: [.copy("LibraryLogos")]),
        .testTarget(name: "NotebookKitTests", dependencies: ["NotebookKit", "ShellCore"]),
        .testTarget(name: "PytoplasmTests", dependencies: ["Pytoplasm", "NotebookKit"]),
    ],
    swiftLanguageModes: [.v5]
)
