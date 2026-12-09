import Foundation

/// A name the notebook's code defined, as the variable inspector lists it.
public struct Variable: Hashable, Sendable, Identifiable {
    public let name: String
    public let type: String
    /// Rows by columns for arrays and tables, the length of other collections, or empty.
    public let size: String
    /// Its value, short, on one line.
    public let value: String
    public var id: String { name }
}

extension KernelClient {
    /// Lists the user's names without running a cell: the code is silent and leaves nothing behind.
    /// Modules, IPython's own names and those starting with `_` are left out.
    static let variablesCode = #"""
    def _pytoplasm_vars():
        import json, reprlib, types
        ip = get_ipython()
        hidden = set(getattr(ip, 'user_ns_hidden', {}))
        short = reprlib.Repr()
        short.maxstring = short.maxother = 120
        short.maxlist = short.maxtuple = short.maxdict = short.maxset = 8
        found = []
        for name, value in list(ip.user_ns.items()):
            if name.startswith('_') or name in hidden or isinstance(value, types.ModuleType):
                continue
            shape = getattr(value, 'shape', None)
            if isinstance(shape, tuple):
                size = ' × '.join(str(n) for n in shape)
            elif hasattr(value, '__len__') and not isinstance(value, (str, bytes, type)):
                try:
                    size = str(len(value))
                except Exception:
                    size = ''
            else:
                size = ''
            try:
                text = short.repr(value)
            except Exception as e:
                text = '<' + type(e).__name__ + '>'
            text = ' '.join(text.split())
            found.append({'name': name, 'type': type(value).__name__, 'size': size, 'value': text[:200]})
        print('\x1fPYTOPLASMVARS' + json.dumps(found))
    try:
        _pytoplasm_vars()
    finally:
        del _pytoplasm_vars
    """#

    static func parseVariables(_ output: String) -> [Variable]? {
        let mark = "\u{1f}PYTOPLASMVARS"
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix(mark) }),
              let list = try? JSON.parse(Data(line.dropFirst(mark.count).utf8)).array else { return nil }
        return list.compactMap { item in
            guard let name = item["name"]?.string else { return nil }
            return Variable(name: name, type: item["type"]?.string ?? "", size: item["size"]?.string ?? "",
                            value: item["value"]?.string ?? "")
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Writes out one value in full: the first rows of a table, an array as NumPy prints it, other things laid out.
    /// The name goes in as text, not as code.
    static func detailCode(_ name: String) -> String {
        let literal = String(decoding: JSON.string(name).serialized(indent: false), as: UTF8.self)
        return #"""
        def _pytoplasm_detail(name):
            import json, pprint
            ns = get_ipython().user_ns
            if name not in ns:
                return
            value = ns[name]
            try:
                if hasattr(value, 'to_string') and hasattr(value, 'head'):
                    text = value.head(100).to_string()
                    if len(value) > 100:
                        text += '\n… ' + str(len(value) - 100) + ' more rows'
                elif isinstance(value, str):
                    text = value
                elif type(value).__module__.split('.')[0] in ('numpy', 'torch', 'tensorflow', 'jax'):
                    text = repr(value)
                else:
                    text = pprint.pformat(value, width=100, compact=True)
            except Exception as e:
                text = '<' + type(e).__name__ + ': ' + str(e) + '>'
            more = len(text) > 20000
            print('\x1fPYTOPLASMDETAIL' + json.dumps(text[:20000] + ('\n… and more' if more else '')))
        try:
            _pytoplasm_detail(json.loads(NAME))
        finally:
            del _pytoplasm_detail
        """#.replacingOccurrences(of: "json.loads(NAME)", with: "__import__('json').loads(\(pythonLiteral(literal)))")
    }

    /// Text as a Python string that says exactly that, whatever is in it.
    static func pythonLiteral(_ text: String) -> String {
        "bytes.fromhex('" + text.utf8.map { String(format: "%02x", $0) }.joined() + "').decode()"
    }

    static func parseDetail(_ output: String) -> String? {
        let mark = "\u{1f}PYTOPLASMDETAIL"
        guard let line = output.split(separator: "\n").last(where: { $0.hasPrefix(mark) }) else { return nil }
        return (try? JSON.parse(Data(line.dropFirst(mark.count).utf8)))?.string
    }

    /// The whole value of one name. Nil if it is gone.
    public func detail(of name: String) async -> String? {
        var printed = ""
        let outcome = await execute(Self.detailCode(name), silent: true) { event in
            if case .output(let output) = event, output["output_type"]?.string == "stream" {
                printed += output["text"]?.text ?? ""
            }
        }
        return outcome == .ok ? Self.parseDetail(printed) : nil
    }

    public func variables() async -> [Variable]? {
        var printed = ""
        let outcome = await execute(Self.variablesCode, silent: true) { event in
            if case .output(let output) = event, output["output_type"]?.string == "stream" {
                printed += output["text"]?.text ?? ""
            }
        }
        guard outcome == .ok else { return nil }
        return Self.parseVariables(printed)
    }
}
