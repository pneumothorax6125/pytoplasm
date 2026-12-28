import AppKit
import NotebookKit
import SwiftUI

/// Light, dark, or as the Mac is set.
@MainActor
enum Appearance {
    static let key = "Appearance"

    static func apply() {
        switch UserDefaults.standard.string(forKey: key) {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }
}

/// The text size chosen for the whole Mac, under System Settings > Accessibility > Display > Text Size.
/// The notebook's page grows and shrinks with it, on top of its own zoom.
@MainActor @Observable
final class SystemText {
    static let shared = SystemText()
    static let key = "FollowSystemTextSize"

    /// What the page's sizes are multiplied by. 1 at the Mac's usual size.
    /// Set by `refresh`, and by tests.
    var scale: CGFloat = 1

    /// The Mac's body text is 13 points unless it was made larger or smaller.
    nonisolated static func scale(forBodySize size: CGFloat, follows: Bool) -> CGFloat {
        guard follows, size > 0 else { return 1 }
        return min(2.5, max(0.75, (size / 13 * 100).rounded() / 100))
    }

    /// The steps of the Mac's Text Size slider, in points, by the names the Mac keeps them under.
    /// `XXXS`, `DEFAULT` and `XXXL` are names the Mac's Accessibility settings use themselves, and the ones
    /// between follow them. Any other name (as `Custom`, or a larger step) is not in the table and falls back
    /// to the size of the system's body text.
    nonisolated static let points: [String: CGFloat] = [
        "XXXS": 9, "XXS": 10, "XS": 11, "S": 12, "DEFAULT": 13, "M": 13, "L": 14, "XL": 15, "XXL": 16, "XXXL": 17,
    ]

    /// The body text size that a step of the slider means, or nil for a name that is not known.
    nonisolated static func bodySize(forCategory name: String?) -> CGFloat? { name.flatMap { points[$0.uppercased()] } }

    /// The step chosen for the whole Mac, as it is kept: `DEFAULT` unless it was changed.
    nonisolated static func category() -> String? {
        let value = CFPreferencesCopyAppValue("FontSizeCategory" as CFString, "com.apple.universalaccess" as CFString)
        return (value as? [String: Any])?["global"] as? String
    }

    /// Read again whenever the app comes forward, as the setting is changed in another app.
    func refresh() {
        let follows = UserDefaults.standard.object(forKey: Self.key) as? Bool ?? true
        // The setting itself, as the system applies it only to apps it knows. Otherwise what the system's fonts say.
        let size = Self.bodySize(forCategory: Self.category()) ?? NSFont.preferredFont(forTextStyle: .body).pointSize
        let new = Self.scale(forBodySize: size, follows: follows)
        if new != scale { scale = new }
    }
}

extension Zoom {
    /// A stop as Settings names it, such as "125%".
    static func label(_ stop: Double, locale: Locale = .current) -> String {
        stop.formatted(.percent.locale(locale))
    }
}

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Code", systemImage: "chevron.left.forwardslash.chevron.right") { CodeSettings() }
            Tab("Python", systemImage: "shippingbox") { PythonSettings() }
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    private let state = AppState.shared
    @AppStorage(Appearance.key) private var appearance = "system"
    @AppStorage(SystemText.key) private var followsSystem = true

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $appearance) {
                    Text("As the Mac").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .onChange(of: appearance) { Appearance.apply() }
                Picker("Notebook text size", selection: Binding(get: { state.zoom.stop }, set: { state.zoom.set($0) })) {
                    ForEach(Zoom.stops, id: \.self) { Text(Zoom.label($0)).tag($0) }
                }
                Toggle("Follow the Mac’s text size", isOn: $followsSystem)
                    .onChange(of: followsSystem) { SystemText.shared.refresh() }
            } footer: {
                Text("The text size is also changed with Command-Plus and Command-Minus, or by pinching. The Mac’s own is under System Settings > Accessibility > Display.")
                    .foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Notebooks folder") {
                    HStack {
                        Text(Self.short(state.root)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            .help(state.root.path)
                        Button("Choose…") { chooseFolder() }
                    }
                }
            } footer: {
                Text("Open notebooks are saved before Pytoplasm moves to another folder.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    static func short(_ url: URL) -> String { (url.path as NSString).abbreviatingWithTildeInPath }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = state.root
        panel.prompt = "Use This Folder"
        guard panel.runModal() == .OK, let url = panel.url, url.standardizedFileURL != state.root.standardizedFileURL else { return }
        state.use(folder: url)
    }
}

private struct CodeSettings: View {
    @Bindable private var font = CodeFont.shared
    @Bindable private var syntax = SyntaxStyle.shared
    @State private var families: [String] = []

    private static let sample = """
        def greet(name):
            return f"Hello, {name}!"  # 0O 1lI

        print(greet("Pytoplasm"))
        """

    var body: some View {
        Form {
            Section {
                Picker("Code font", selection: $font.family) {
                    Text("System (SF Mono)").tag("")
                    Divider()
                    if !font.family.isEmpty, !families.contains(font.family) {
                        Text(families.isEmpty ? font.family : "\(font.family) (not installed)").tag(font.family)
                    }
                    ForEach(families, id: \.self) { Text($0).tag($0) }
                }
                Picker("Syntax colors", selection: $syntax.theme) {
                    ForEach(SyntaxTheme.allCases) { Text($0.name).tag($0) }
                }
                Text(Theme.python(Self.sample, zoom: 1))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .accessibilityLabel("Sample of the code font")
            }
            CodeAidSettings()
        }
        .formStyle(.grouped)
        // It has the most in it, so it scrolls from here on, and the window stays a size that fits a small screen.
        .frame(height: 460)
        .onAppear { families = CodeFont.installed() }
    }
}

private struct PythonSettings: View {
    private let state = AppState.shared
    @State private var creating = false
    @State private var problem: String?
    @State private var showsPackages = false

    var body: some View {
        Form {
            ServerSettings()
            Section {
                LabeledContent("Environment") {
                    HStack {
                        Text(GeneralSettings.short(state.venv)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            .help(state.venv.path)
                        Button("Choose…") { choose() }
                    }
                }
                if !state.hasPython {
                    HStack {
                        Label("There is no Python here.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Spacer()
                        if creating { ProgressView().controlSize(.small) }
                        Button("Create It") { create() }.disabled(creating)
                    }
                } else {
                    HStack {
                        Text("What can be imported in the notebooks.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Packages…") { showsPackages = true }
                    }
                }
                if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            } header: {
                Text("Python on This Mac")
            } footer: {
                Text("A folder made by python3 -m venv, with Jupyter in it. Creating one downloads Jupyter and a few libraries, and Python itself if the Mac has none. It takes a few minutes.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showsPackages) { PackagesView(python: state.python) }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.showsHiddenFiles = true
        panel.directoryURL = state.venv.deletingLastPathComponent()
        panel.message = "Choose the folder of a Python environment, such as .venv."
        panel.prompt = "Use This Environment"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard FileManager.default.isExecutableFile(atPath: url.appendingPathComponent("bin/python").path) else {
            problem = "There is no Python in “\(url.lastPathComponent)”. An environment has a bin folder with python in it."
            return
        }
        problem = nil
        state.use(environment: url)
    }

    private func create() {
        let place = state.venv
        creating = true
        problem = nil
        Task {
            let failed = await PythonEnvironment.create(at: place)
            creating = false
            problem = failed
            if failed == nil { state.use(environment: place) }
        }
    }
}

enum PythonEnvironment {
    /// A Python that someone installed on this Mac, from Homebrew or python.org, to make an environment from.
    static var installed: URL? {
        ["/opt/homebrew/bin/python3", "/usr/local/bin/python3"].map { URL(fileURLWithPath: $0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The Mac's own Python, which is only real with Apple's developer tools. Without them /usr/bin/python3 is a
    /// stand-in that asks to install them, so it is not run to find out.
    static var apple: URL? {
        let tools = ["/Library/Developer/CommandLineTools/usr/bin/python3", "/Applications/Xcode.app/Contents/Developer/usr/bin/python3"]
        return tools.contains { FileManager.default.isExecutableFile(atPath: $0) } ? URL(fileURLWithPath: "/usr/bin/python3") : nil
    }

    /// What a new environment gets: Jupyter to run code, and what the first notebooks of someone learning import.
    static let starters = ["jupyter-server", "ipykernel", "numpy", "pandas", "matplotlib", "jupysql"]

    /// Makes an environment with what Pytoplasm needs to run code, saying what it is doing meanwhile.
    /// With no Python on the Mac, it downloads one. Returns what went wrong, or nil. Nothing stays behind if it fails.
    static func create(at place: URL, progress: @escaping @MainActor @Sendable (String) -> Void = { _ in }) async -> String? {
        guard !FileManager.default.fileExists(atPath: place.path) else { return "There is already something at \(place.path)." }
        try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let failed = await makeEnvironment(at: place, progress: progress) {
            try? FileManager.default.removeItem(at: place)
            return failed
        }
        await progress("Installing Jupyter and the first libraries…")
        let python = place.appendingPathComponent("bin/python")
        let result = await PythonTool.run(python, ["-m", "pip", "install", "--disable-pip-version-check"] + starters)
        if let result, result.status == 0 { return nil }
        try? FileManager.default.removeItem(at: place)
        return result.map { "Could not install Jupyter. \(last($0.errors))" } ?? "Python could not be started."
    }

    /// The bare environment: from a Python that is installed, or else from one that is downloaded for it.
    private static func makeEnvironment(at place: URL, progress: @MainActor @Sendable (String) -> Void) async -> String? {
        if let python = installed {
            await progress("Making a Python environment…")
            guard let made = await PythonTool.run(python, ["-m", "venv", place.path]) else { return "Python could not be started." }
            return made.status == 0 ? nil : "Could not make the environment. \(last(made.errors))"
        }
        await progress("Downloading Python…")
        switch await PythonDownload.tool() {
        case .success(let uv):
            // Only a Python of its own: looking for others would run the Mac's stand-in. With pip, which adds packages later.
            let made = await PythonTool.run(uv, ["venv", "--seed", "--python-preference", "only-managed", "--python", PythonDownload.version, place.path])
            guard let made else { return "The downloaded tool could not be started." }
            return made.status == 0 ? nil : "Could not download Python. \(last(made.errors))"
        case .failure(let problem):
            // Without the internet, the Mac's own will do if it is there.
            guard let python = apple else {
                return "Could not download Python. \(problem.message) Check the internet connection and try again, or install Python from python.org."
            }
            await progress("Making a Python environment…")
            guard let made = await PythonTool.run(python, ["-m", "venv", place.path]) else { return "Python could not be started." }
            return made.status == 0 ? nil : "Could not make the environment. \(last(made.errors))"
        }
    }

    static func last(_ errors: String) -> String {
        String((errors.split(separator: "\n").last { !$0.allSatisfy(\.isWhitespace) } ?? "").prefix(300))
    }

    struct Package: Identifiable, Equatable, Sendable {
        let name: String
        let version: String
        var id: String { name }
    }

    static func packages(_ python: URL) async -> [Package]? {
        guard let result = await PythonTool.run(python, ["-m", "pip", "list", "--format=json", "--disable-pip-version-check"]),
              result.status == 0, let list = (try? JSON.parse(Data(result.output.utf8)))?.array else { return nil }
        return list.compactMap { item in
            guard let name = item["name"]?.string else { return nil }
            return Package(name: name, version: item["version"]?.string ?? "")
        }
    }

    /// A name as pip takes it, with a version if wanted: `pandas`, `scikit-learn==1.5`, `jax[cpu]`. Nothing that pip
    /// would read as an option or a file.
    static func isPackageName(_ name: String) -> Bool {
        name.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9._\-]*(\[[A-Za-z0-9._,\-]+\])?([=<>~!]=?[A-Za-z0-9.*+!\-]+)?/#) != nil
    }

    static func install(_ name: String, python: URL) async -> String? {
        guard isPackageName(name) else { return "“\(name)” is not the name of a package." }
        guard let result = await PythonTool.run(python, ["-m", "pip", "install", "--disable-pip-version-check", name]) else {
            return "Python could not be started."
        }
        return result.status == 0 ? nil : "Could not install \(name). \(last(result.errors))"
    }
}

/// Settings > Python > Packages: what is installed, and installing more.
private struct PackagesView: View {
    let python: URL
    @Environment(\.dismiss) private var dismiss
    @State private var packages: [PythonEnvironment.Package]?
    @State private var search = ""
    @State private var name = ""
    @State private var installing = false
    @State private var message: String?
    @State private var failed = false
    @FocusState private var typing: Bool

    private var shown: [PythonEnvironment.Package] {
        let all = packages ?? []
        return search.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Package to install, such as pandas", text: $name)
                    .focused($typing)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .modifier(FieldWell(focused: typing))
                    .autocorrectionDisabled()
                    .onSubmit(install)
                if installing { ProgressView().controlSize(.small) }
                Button("Install", action: install).disabled(installing || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(12)
            if let message {
                Text(message).font(.callout).foregroundStyle(failed ? .red : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.bottom, 8)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Divider()
            Group {
                if packages == nil {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(shown) { package in
                        LabeledContent(package.name) { Text(package.version).monospacedDigit() }
                    }
                    .searchable(text: $search, placement: .toolbar, prompt: "Installed packages")
                }
            }
            .frame(height: 320)
            Divider()
            HStack {
                Text(packages.map { "\($0.count) installed" } ?? "").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 440)
        .task { await load() }
    }

    private func load() async { packages = await PythonEnvironment.packages(python) ?? [] }

    private func install() {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty, !installing else { return }
        installing = true
        message = "Installing \(wanted)…"
        failed = false
        Task {
            let problem = await PythonEnvironment.install(wanted, python: python)
            installing = false
            failed = problem != nil
            message = problem ?? "Installed \(wanted). A notebook that is running sees it after its kernel is restarted, or at once if it was not imported yet."
            if problem == nil { name = "" }
            await load()
        }
    }
}
