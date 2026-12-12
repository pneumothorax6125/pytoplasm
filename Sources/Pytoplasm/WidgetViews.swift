import AppKit
import NotebookKit
import SwiftUI

/// An ipywidgets view in a cell's output, drawn with native controls.
struct WidgetOutput: View {
    let model: String
    /// Shown when the kernel no longer has the model, as after reopening the notebook.
    let text: String
    let place: FindPlace
    let finder: NotebookFinder
    let click: () -> Void
    @Environment(\.widgets) private var widgets
    @Environment(\.zoom) private var zoom

    var body: some View {
        if let widgets, widgets[model] != nil {
            WidgetView(id: model, store: widgets, place: place, finder: finder, click: click)
                .font(.system(size: 13 * zoom))
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 4 * zoom) {
                if !text.isEmpty { Text(verbatim: text).font(Font(Theme.code(zoom))).textSelection(.enabled) }
                Text("Run the cell to show this widget.").font(.system(size: 12 * zoom)).foregroundStyle(.secondary)
            }
        }
    }
}

/// One model, and the models inside it.
struct WidgetView: View {
    let id: String
    let store: WidgetStore
    let place: FindPlace
    let finder: NotebookFinder
    let click: () -> Void
    @Environment(\.zoom) private var zoom

    var body: some View {
        if let model = store[id] {
            let layout = model.model("layout").flatMap { store[$0] }
            if layout?["display"]?.string != "none", layout?["visibility"]?.string != "hidden" {
                content(model).disabled(model["disabled"]?.bool ?? false)
            }
        }
    }

    private func child(_ id: String) -> WidgetView { WidgetView(id: id, store: store, place: place, finder: finder, click: click) }

    private func string(_ model: WidgetModel, _ key: String) -> Binding<String> {
        Binding { model[key]?.string ?? "" } set: { store.set(model.id, [key: .string($0)]) }
    }

    private func bool(_ model: WidgetModel, _ key: String = "value") -> Binding<Bool> {
        Binding { model[key]?.bool ?? false } set: { store.set(model.id, [key: .bool($0)]) }
    }

    /// The index of the chosen option, with nil for none.
    private func index(_ model: WidgetModel) -> Binding<Int> {
        Binding { model["index"]?.int ?? -1 } set: { store.set(model.id, ["index": $0 < 0 ? .null : .int($0)]) }
    }

    private func labels(_ model: WidgetModel) -> [String] { model["_options_labels"]?.array?.compactMap(\.string) ?? [] }

    /// What `description` says, to the left as in Jupyter.
    @ViewBuilder private func labeled(_ model: WidgetModel, @ViewBuilder _ control: () -> some View) -> some View {
        let description = model["description"]?.string ?? ""
        HStack(alignment: .center, spacing: 8 * zoom) {
            if !description.isEmpty {
                Text(verbatim: description).lineLimit(1).frame(minWidth: 60 * zoom, alignment: .trailing)
                    .help(model["description_tooltip"]?.string ?? model["tooltip"]?.string ?? "")
            }
            control()
        }
    }

    @ViewBuilder private func content(_ model: WidgetModel) -> some View {
        switch model.name {
        case "IntSliderModel", "FloatSliderModel", "FloatLogSliderModel":
            WidgetSlider(model: model, store: store, log: model.name == "FloatLogSliderModel", integer: model.name == "IntSliderModel")
                .modifier(Labeled(model: model))
        case "IntRangeSliderModel", "FloatRangeSliderModel":
            WidgetRange(model: model, store: store, integer: model.name == "IntRangeSliderModel").modifier(Labeled(model: model))
        case "SelectionSliderModel", "SelectionRangeSliderModel":
            let options = labels(model)
            labeled(model) {
                let at = model["index"]?.int ?? 0
                Slider(value: Binding { Double(max(0, model["index"]?.int ?? model["index"]?.array?.first?.int ?? 0)) } set: {
                    store.set(model.id, ["index": .int(Int($0.rounded()))])
                }, in: 0...Double(max(1, options.count - 1)), step: 1).frame(width: 220 * zoom)
                .accessibilityLabel(model.label)
                .accessibilityValue(options.indices.contains(at) ? options[at] : "")
                Text(verbatim: options.indices.contains(at) ? options[at] : "").monospacedDigit()
            }
        case "IntProgressModel", "FloatProgressModel":
            let low = model["min"]?.double ?? 0, high = model["max"]?.double ?? 100
            labeled(model) {
                ProgressView(value: min(max((model["value"]?.double ?? 0) - low, 0), max(high - low, 1e-9)), total: max(high - low, 1e-9))
                    .frame(width: 220 * zoom)
                    .tint(barColor(model))
                    .accessibilityLabel(model.label)
            }
        case "TextModel", "PasswordModel", "ComboboxModel":
            labeled(model) {
                WidgetTextField(model: model, text: string(model, "value"), secure: model.name == "PasswordModel") {
                    store.event(model.id, "submit")
                }
            }
        case "TextareaModel":
            labeled(model) { WidgetTextArea(model: model, text: string(model, "value")) }
        case "IntTextModel", "FloatTextModel", "BoundedIntTextModel", "BoundedFloatTextModel":
            WidgetNumberField(model: model, store: store, integer: model.name.contains("Int")).modifier(Labeled(model: model))
        case "CheckboxModel":
            labeled(model) { Toggle(model.label, isOn: bool(model)).labelsHidden().toggleStyle(.checkbox) }
        case "ToggleButtonModel":
            Toggle(isOn: bool(model)) {
                Label(model["description"]?.string ?? "", systemImage: symbol(model["icon"]?.string) ?? "")
                    .labelStyle(.titleOnly)
            }
            .toggleStyle(.button)
            .help(model["tooltip"]?.string ?? "")
        case "ValidModel":
            labeled(model) {
                let valid = model["value"]?.bool ?? false
                Label(valid ? "" : (model["readout"]?.string ?? "Invalid"), systemImage: valid ? "checkmark" : "xmark")
                    .foregroundStyle(valid ? .green : .red)
            }
        case "ButtonModel":
            Button {
                store.event(model.id, "click")
            } label: {
                if let icon = symbol(model["icon"]?.string) {
                    Label(model["description"]?.string ?? "", systemImage: icon)
                } else {
                    Text(verbatim: model["description"]?.string ?? "")
                }
            }
            .help(model["tooltip"]?.string ?? "")
            .tint(buttonColor(model["button_style"]?.string))
            // A control, so glass, as the app's other buttons; not AppKit's grey slab.
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
        case "DropdownModel":
            let options = labels(model)
            labeled(model) {
                Picker(model.label, selection: index(model)) {
                    if model["index"]?.int == nil { Text("").tag(-1) }
                    ForEach(Array(options.enumerated()), id: \.offset) { Text(verbatim: $1).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        case "RadioButtonsModel":
            let options = labels(model)
            labeled(model) {
                Picker(model.label, selection: index(model)) {
                    ForEach(Array(options.enumerated()), id: \.offset) { Text(verbatim: $1).tag($0) }
                }
                .labelsHidden().pickerStyle(.radioGroup)
            }
        case "ToggleButtonsModel":
            let options = labels(model)
            labeled(model) {
                Picker(model.label, selection: index(model)) {
                    ForEach(Array(options.enumerated()), id: \.offset) { Text(verbatim: $1).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
        case "SelectModel", "SelectMultipleModel":
            WidgetList(model: model, store: store, multiple: model.name == "SelectMultipleModel").modifier(Labeled(model: model))
        case "ColorPickerModel":
            labeled(model) {
                ColorPicker(model.label, selection: Binding {
                    Color(nsColor: NSColor(hex: model["value"]?.string ?? "") ?? .black)
                } set: {
                    store.set(model.id, ["value": .string(NSColor($0).hex)])
                }).labelsHidden()
                Text(verbatim: model["value"]?.string ?? "").monospaced().foregroundStyle(.secondary)
            }
        case "LabelModel":
            labeled(model) { Text(verbatim: model["value"]?.string ?? "").textSelection(.enabled) }
        case "HTMLModel", "HTMLMathModel":
            labeled(model) { HTMLOutput(html: model["value"]?.string ?? "") }
        case "HBoxModel", "GridBoxModel":
            HStack(alignment: .top, spacing: 10 * zoom) { ForEach(model.models("children"), id: \.self) { child($0) } }
        case "BoxModel", "VBoxModel":
            VStack(alignment: .leading, spacing: 6 * zoom) { ForEach(model.models("children"), id: \.self) { child($0) } }
        case "TabModel", "AccordionModel", "StackModel":
            WidgetTabs(model: model, store: store) { child($0) }
        case "OutputModel":
            VStack(alignment: .leading, spacing: 6 * zoom) {
                ForEach(model.outputs) { item in
                    OutputView(item: item, click: click, place: FindPlace(cell: place.cell, output: item.id), finder: finder)
                }
            }
        case "LayoutModel", "DescriptionStyleModel", "SliderStyleModel", "ButtonStyleModel", "ProgressStyleModel",
             "ToggleButtonStyleModel", "ToggleButtonsStyleModel", "CheckboxStyleModel", "TextStyleModel", "LabelStyleModel",
             "HTMLStyleModel", "HTMLMathStyleModel":
            EmptyView()
        default:
            // A widget of another library, or one this app does not draw itself: Jupyter's own web view of it.
            if let html = store.embedHTML(for: model.id) {
                VStack(alignment: .leading, spacing: 4 * zoom) {
                    HTMLOutput(html: html)
                    Text("\(model.name.replacingOccurrences(of: "Model", with: "")) is drawn by its library, from the web. What you change in it does not reach Python.")
                        .font(.system(size: 11 * zoom)).foregroundStyle(.secondary)
                }
            } else {
                Text("\(model.name.replacingOccurrences(of: "Model", with: "")) is not supported yet.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func barColor(_ model: WidgetModel) -> Color {
        if let style = model["bar_style"]?.string, !style.isEmpty { return buttonColor(style) ?? .accentColor }
        return .accentColor
    }

    private func buttonColor(_ style: String?) -> Color? {
        switch style {
        case "primary": .accentColor
        case "success": .green
        case "info": .teal
        case "warning": .orange
        case "danger": .red
        default: nil
        }
    }

    /// Font Awesome names that have an SF Symbol.
    private func symbol(_ name: String?) -> String? {
        let known = ["check": "checkmark", "plus": "plus", "minus": "minus", "trash": "trash", "refresh": "arrow.clockwise",
                     "play": "play.fill", "stop": "stop.fill", "pause": "pause.fill", "save": "square.and.arrow.down",
                     "download": "arrow.down.circle", "upload": "arrow.up.circle", "search": "magnifyingglass",
                     "times": "xmark", "close": "xmark", "cog": "gearshape", "gear": "gearshape", "star": "star",
                     "heart": "heart", "user": "person", "home": "house", "bolt": "bolt"]
        return name.flatMap { known[$0] }
    }
}

/// `description` beside a control, as in Jupyter.
private struct Labeled: ViewModifier {
    let model: WidgetModel
    @Environment(\.zoom) private var zoom

    func body(content: Content) -> some View {
        let description = model["description"]?.string ?? ""
        HStack(alignment: .center, spacing: 8 * zoom) {
            if !description.isEmpty {
                Text(verbatim: description).lineLimit(1).frame(minWidth: 60 * zoom, alignment: .trailing)
            }
            content
        }
    }
}

/// Sends while dragging, unless `continuous_update` is off, and then when let go.
private struct WidgetSlider: View {
    let model: WidgetModel
    let store: WidgetStore
    let log: Bool
    let integer: Bool
    @State private var dragged: Double?
    @Environment(\.zoom) private var zoom

    private var low: Double { model["min"]?.double ?? 0 }
    private var high: Double { max(model["max"]?.double ?? 100, low) }
    private var base: Double { model["base"]?.double ?? 10 }

    /// The slider moves in exponents for a log slider.
    private var position: Double {
        let value = model["value"]?.double ?? low
        return log ? Foundation.log(max(value, .leastNonzeroMagnitude)) / Foundation.log(base) : value
    }

    private func value(_ position: Double) -> Double { log ? pow(base, position) : position }

    private func send(_ position: Double) {
        let value = value(position)
        store.set(model.id, ["value": integer ? .int(Int(value.rounded())) : .number(value)])
    }

    var body: some View {
        let step = model["step"]?.double ?? (integer ? 1 : 0.1)
        let continuous = model["continuous_update"]?.bool ?? true
        HStack(spacing: 8 * zoom) {
            Slider(value: Binding { dragged ?? position } set: { new in
                let snapped = step > 0 && !log ? low + ((new - low) / step).rounded() * step : new
                if continuous { send(snapped) } else { dragged = snapped }
            }, in: low...max(high, low + 1e-9)) { editing in
                if !editing, let dragged {
                    send(dragged)
                    self.dragged = nil
                }
            }
            .frame(width: 220 * zoom)
            .accessibilityLabel(model.label)
            if model["readout"]?.bool ?? true {
                Text(verbatim: readout(value(dragged ?? position), step: step)).monospacedDigit()
                    .frame(minWidth: 40 * zoom, alignment: .leading)
            }
        }
    }

    private func readout(_ value: Double, step: Double) -> String {
        if integer { return String(Int(value.rounded())) }
        let digits = step > 0 ? max(0, min(6, Int(-Foundation.log10(step).rounded(.down)))) : 2
        return value.formatted(.number.precision(.fractionLength(log ? 3 : max(1, digits))).grouping(.never))
    }
}

private struct WidgetRange: View {
    let model: WidgetModel
    let store: WidgetStore
    let integer: Bool
    @Environment(\.zoom) private var zoom

    var body: some View {
        let low = model["min"]?.double ?? 0, high = max(model["max"]?.double ?? 100, low + 1e-9)
        let pair = model["value"]?.array?.compactMap(\.double) ?? [low, high]
        let lower = pair.first ?? low, upper = pair.last ?? high
        func send(_ a: Double, _ b: Double) {
            let values = [min(a, b), max(a, b)].map { integer ? JSON.int(Int($0.rounded())) : JSON.number($0) }
            store.set(model.id, ["value": .array(values)])
        }
        return HStack(spacing: 8 * zoom) {
            Slider(value: Binding { lower } set: { send($0, upper) }, in: low...high).frame(width: 140 * zoom)
                .accessibilityLabel("\(model.label), lower end")
            Slider(value: Binding { upper } set: { send(lower, $0) }, in: low...high).frame(width: 140 * zoom)
                .accessibilityLabel("\(model.label), upper end")
            Text(verbatim: integer ? "\(Int(lower)) – \(Int(upper))" : "\(lower.formatted()) – \(upper.formatted())").monospacedDigit()
        }
    }
}

/// Sends when the number is done: on Return or leaving the field.
private struct WidgetNumberField: View {
    let model: WidgetModel
    let store: WidgetStore
    let integer: Bool
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.zoom) private var zoom

    private var shown: String {
        integer ? String(model["value"]?.int ?? 0) : (model["value"]?.double ?? 0).formatted(.number.grouping(.never))
    }

    var body: some View {
        TextField("", text: $text)
            .monospacedDigit()
            .accessibilityLabel(model.label)
            .focused($focused)
            .padding(.horizontal, 7 * zoom).padding(.vertical, 4 * zoom)
            .modifier(FieldWell(focused: focused))
            .frame(width: 120 * zoom)
            .onAppear { text = shown }
            .onChange(of: shown) { if !focused { text = shown } }
            .onSubmit(commit)
            .onChange(of: focused) { if !focused { commit() } }
    }

    private func commit() {
        guard var value = Double(text.trimmingCharacters(in: .whitespaces)) else { return text = shown }
        if let low = model["min"]?.double { value = max(low, value) }
        if let high = model["max"]?.double { value = min(high, value) }
        store.set(model.id, ["value": integer ? .int(Int(value.rounded())) : .number(value)])
        text = shown
    }
}

private struct WidgetList: View {
    let model: WidgetModel
    let store: WidgetStore
    let multiple: Bool
    @Environment(\.zoom) private var zoom

    var body: some View {
        let options = model["_options_labels"]?.array?.compactMap(\.string) ?? []
        let chosen = Set(multiple ? (model["index"]?.array?.compactMap(\.int) ?? []) : [model["index"]?.int].compactMap { $0 })
        List(Array(options.enumerated()), id: \.offset, selection: Binding<Set<Int>> { chosen } set: { new in
            if multiple {
                store.set(model.id, ["index": .array(new.sorted().map { .int($0) })])
            } else if let first = new.subtracting(chosen).first ?? new.first {
                store.set(model.id, ["index": .int(first)])
            }
        }) { Text(verbatim: $1) }
        .frame(width: 220 * zoom, height: CGFloat(min(max(model["rows"]?.int ?? options.count, 2), 8)) * 24 * zoom)
        .clipShape(.rect(cornerRadius: Theme.Radius.well))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.well).strokeBorder(Theme.line))
        .accessibilityLabel(model.label)
    }
}

/// A text widget's field, as a well like the app's other fields.
private struct WidgetTextField: View {
    let model: WidgetModel
    @Binding var text: String
    let secure: Bool
    let submit: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.zoom) private var zoom

    var body: some View {
        Group {
            if secure {
                SecureField(model["placeholder"]?.string ?? "", text: $text)
            } else {
                TextField(model["placeholder"]?.string ?? "", text: $text).onSubmit(submit)
            }
        }
        .focused($focused)
        .accessibilityLabel(model.label)
        .padding(.horizontal, 7 * zoom).padding(.vertical, 4 * zoom)
        .modifier(FieldWell(focused: focused))
        .frame(width: 260 * zoom)
    }
}

/// A text area widget, as a well like the app's other fields.
private struct WidgetTextArea: View {
    let model: WidgetModel
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.zoom) private var zoom

    var body: some View {
        TextEditor(text: $text).font(.system(size: 13 * zoom))
            .scrollContentBackground(.hidden)
            .focused($focused)
            .accessibilityLabel(model.label)
            .padding(4 * zoom)
            .modifier(FieldWell(focused: focused))
            .frame(width: 320 * zoom, height: CGFloat(max(2, model["rows"]?.int ?? 4)) * 18 * zoom)
    }
}

/// Tabs show one child at a time. An accordion is shown as sections that open one at a time.
private struct WidgetTabs<Child: View>: View {
    let model: WidgetModel
    let store: WidgetStore
    let child: (String) -> Child
    @Environment(\.zoom) private var zoom

    var body: some View {
        let children = model.models("children")
        let titles = model["titles"]?.array?.map { $0.string ?? "" } ?? []
        let selected = model["selected_index"]?.int
        func title(_ index: Int) -> String {
            index < titles.count && !titles[index].isEmpty ? titles[index] : "Page \(index + 1)"
        }
        return VStack(alignment: .leading, spacing: 8 * zoom) {
            if model.name == "AccordionModel" {
                ForEach(Array(children.enumerated()), id: \.offset) { index, id in
                    DisclosureGroup(isExpanded: Binding { selected == index } set: {
                        store.set(model.id, ["selected_index": $0 ? .int(index) : .null])
                    }) {
                        child(id).padding(.vertical, 4 * zoom)
                    } label: { Text(verbatim: title(index)) }
                }
            } else {
                if model.name == "TabModel" {
                    Picker("", selection: Binding { selected ?? 0 } set: { store.set(model.id, ["selected_index": .int($0)]) }) {
                        ForEach(children.indices, id: \.self) { Text(verbatim: title($0)).tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                if let selected, children.indices.contains(selected) { child(children[selected]) }
            }
        }
    }
}

private extension WidgetModel {
    /// What `description` says: shown beside the control, and its name to VoiceOver.
    var label: String { self["description"]?.string ?? "" }
}

extension NSColor {
    /// `#rrggbb`, or a CSS name such as `blue`.
    convenience init?(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces).lowercased()
        let names = ["black": "000000", "white": "ffffff", "red": "ff0000", "green": "008000", "blue": "0000ff",
                     "yellow": "ffff00", "orange": "ffa500", "purple": "800080", "gray": "808080", "grey": "808080"]
        if let named = names[text] { text = named }
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6, let value = Int(text, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var hex: String {
        let color = usingColorSpace(.sRGB) ?? self
        let parts = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        return "#" + parts.map { String(format: "%02x", min(max($0, 0), 255)) }.joined()
    }
}
