import Foundation

/// Finds text in the cells of many notebooks, read from their files.
public enum NotebookSearch {
    public struct Hit: Identifiable, Hashable, Sendable {
        public let url: URL
        /// The cell's place in the notebook, from 0.
        public let cell: Int
        /// The line with the text, without the space around it.
        public let line: String
        public var id: String { "\(url.path)#\(cell)#\(line)" }
    }

    /// At most `perNotebook` lines of each notebook, so that one long notebook does not crowd out the rest.
    /// Returns early, with what it has, when its task is cancelled.
    public static func search(_ query: String, in files: [URL], perNotebook: Int = 4, limit: Int = 120) -> [Hit] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return [] }
        var hits: [Hit] = []
        for url in files {
            if Task.isCancelled || hits.count >= limit { break }
            // Not worth parsing a file that does not have the text at all. Quotes and backslashes are written
            // otherwise in the file, so they cannot be looked for there.
            let plain = !query.contains { $0 == "\"" || $0 == "\\" }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                  !plain || String(decoding: data, as: UTF8.self).range(of: query, options: .caseInsensitive) != nil,
                  let cells = (try? JSON.parse(data))?["cells"]?.array else { continue }
            var found = 0
            search: for (index, cell) in cells.enumerated() {
                guard let source = cell["source"]?.text else { continue }
                for line in source.split(separator: "\n") where line.range(of: query, options: .caseInsensitive) != nil {
                    hits.append(Hit(url: url, cell: index, line: String(line.trimmingCharacters(in: .whitespaces).prefix(200))))
                    found += 1
                    if found >= perNotebook { break search }
                }
            }
        }
        return hits
    }
}
