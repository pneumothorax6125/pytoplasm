import Foundation
import Observation

extension JSON {
    public static func number(_ value: Double) -> JSON {
        value.isFinite ? .number(value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) + ".0" : String(value)) : .null
    }

    /// The members of an object, by key.
    public var dictionary: [String: JSON]? {
        members.map { Dictionary($0.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last }) }
    }
}

/// One ipywidgets model, kept in step with the kernel through a comm.
@MainActor @Observable
public final class WidgetModel: Identifiable {
    public let id: String
    /// Such as `IntSliderModel`.
    public let name: String
    public private(set) var state: [String: JSON]
    /// What an Output widget has caught. It is not sent back.
    public internal(set) var outputs: [CellOutput] = []
    /// An Output widget clears when the next output comes.
    var clearsOnNext = false

    init(id: String, name: String, state: [String: JSON]) {
        self.id = id
        self.name = name
        self.state = state
    }

    public subscript(key: String) -> JSON? { state[key] }

    func merge(_ changes: [String: JSON]) {
        for (key, value) in changes { state[key] = value }
    }

    /// The ids of the models in `children` and such, written `IPY_MODEL_<id>`.
    public func models(_ key: String) -> [String] {
        state[key]?.array?.compactMap { $0.string.flatMap(Self.reference) } ?? []
    }

    public func model(_ key: String) -> String? { state[key]?.string.flatMap(Self.reference) }

    static func reference(_ text: String) -> String? {
        text.hasPrefix("IPY_MODEL_") ? String(text.dropFirst("IPY_MODEL_".count)) : nil
    }
}

/// The widgets of one kernel: `ipywidgets` sliders, buttons, boxes and Output widgets, which `interact` uses.
@MainActor @Observable
public final class WidgetStore {
    public static let target = "jupyter.widget"
    public static let mimeType = "application/vnd.jupyter.widget-view+json"

    public private(set) var models: [String: WidgetModel] = [:]
    /// Sends a comm message to the kernel: the comm and its data. Set by the kernel client.
    @ObservationIgnored var send: ((String, JSON) -> Void)?

    public init() {}

    public subscript(id: String) -> WidgetModel? { models[id] }

    /// Forgets everything, as when the kernel restarts.
    public func reset() { models = [:] }

    // MARK: From the kernel

    /// Takes a comm message. Returns whether it was one for widgets.
    @discardableResult
    func handle(type: String, content: JSON) -> Bool {
        let id = content["comm_id"]?.string ?? ""
        switch type {
        case "comm_open":
            guard content["target_name"]?.string == Self.target else { return false }
            let state = content["data"]?["state"]?.dictionary ?? [:]
            models[id] = WidgetModel(id: id, name: state["_model_name"]?.string ?? "", state: state)
            return true
        case "comm_msg":
            guard let model = models[id] else { return false }
            let data = content["data"] ?? .dict([:])
            // An echo is what this app sent, coming back.
            if data["method"]?.string == "update", let state = data["state"]?.dictionary { model.merge(state) }
            return true
        case "comm_close":
            return models.removeValue(forKey: id) != nil
        default:
            return false
        }
    }

    /// The Output widget that catches the output of this request, if one does.
    func catcher(for parent: String) -> WidgetModel? {
        guard !parent.isEmpty else { return nil }
        return models.values.first { $0.name == "OutputModel" && $0.state["msg_id"]?.string == parent }
    }

    func catchOutput(_ output: JSON, in model: WidgetModel) {
        if model.clearsOnNext {
            model.outputs = []
            model.clearsOnNext = false
        }
        if output["output_type"]?.string == "stream", let last = model.outputs.last?.stream, last.name == output["name"] {
            last.append(output["text"]?.text ?? "")
        } else {
            model.outputs.append(CellOutput(output))
        }
    }

    func clear(_ model: WidgetModel, wait: Bool) {
        if wait { model.clearsOnNext = true } else { model.outputs = [] }
    }

    // MARK: Widgets of other libraries

    /// A page that shows a widget this app has no view of its own for, such as a map or a 3D plot from another
    /// library. It is drawn by Jupyter's own widget manager for web pages, which fetches the library's part from
    /// the web, from the state the kernel sent. Changes made on the page stay on the page: they do not reach Python.
    public func embedHTML(for id: String) -> String? {
        guard models[id] != nil else { return nil }
        // All of them, as a widget names its layout, style and children by their ids.
        let state = JSON.dict(Dictionary(uniqueKeysWithValues: models.map { key, model in
            (key, JSON.dict([
                "model_name": .string(model.name),
                "model_module": model.state["_model_module"] ?? .string("@jupyter-widgets/controls"),
                "model_module_version": model.state["_model_module_version"] ?? .string("*"),
                "state": .dict(model.state),
            ]))
        }))
        let all = JSON.dict(["version_major": .int(2), "version_minor": .int(0), "state": state])
        let view = JSON.dict(["version_major": .int(2), "version_minor": .int(0), "model_id": .string(id)])
        // Text in a script must not end the script.
        func text(_ json: JSON) -> String {
            String(decoding: json.serialized(indent: false), as: UTF8.self).replacingOccurrences(of: "</", with: "<\\/")
        }
        return """
            <script src="https://cdn.jsdelivr.net/npm/requirejs@2.3.6/require.min.js"></script>
            <script type="application/vnd.jupyter.widget-state+json">\(text(all))</script>
            <script type="application/vnd.jupyter.widget-view+json">\(text(view))</script>
            <script src="https://cdn.jsdelivr.net/npm/@jupyter-widgets/html-manager@1.0.11/dist/embed-amd.js"></script>
            """
    }

    // MARK: From the page

    /// Changes the model here and in the kernel.
    public func set(_ id: String, _ changes: [String: JSON]) {
        guard let model = models[id] else { return }
        model.merge(changes)
        send?(id, .dict(["method": .string("update"), "state": .dict(changes), "buffer_paths": .array([])]))
    }

    /// Such as a button's click.
    public func event(_ id: String, _ name: String) {
        send?(id, .dict(["method": .string("custom"), "content": .dict(["event": .string(name)])]))
    }
}
