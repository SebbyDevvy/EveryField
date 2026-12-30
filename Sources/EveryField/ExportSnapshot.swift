import Foundation

/// An export, taken apart so that two can be compared.
///
/// JSON becomes the values found at each path, such as `notes[].title`, in no particular order. That way a list
/// that only comes out in another order doesn't count as a change. Other text is compared line by line, and
/// anything else as a whole.
struct ExportSnapshot {
    /// How often each value occurs at each path.
    private var values: [String: [String: Int]] = [:]

    var paths: Set<String> { Set(values.keys) }

    init(_ data: Data) {
        if let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) {
            add(json, at: "")
        } else if let text = String(data: data, encoding: .utf8) {
            for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                add(value: String(line), at: "\(number)")
            }
        } else {
            add(value: data.base64EncodedString(), at: "")
        }
    }

    /// Whether this export has something that the exports before and after it agree on, but it doesn't.
    ///
    /// A path where those two differ is noise, such as the time of the export.
    func differs(from before: ExportSnapshot, and after: ExportSnapshot) -> Bool {
        paths.union(before.paths).contains { path in
            before.values[path] == after.values[path] && values[path] != before.values[path]
        }
    }

    private mutating func add(value: String, at path: String) {
        values[path, default: [:]][value, default: 0] += 1
    }

    private mutating func add(_ json: Any, at path: String) {
        switch json {
        case let object as [String: Any]:
            add(value: "object", at: path)
            for (key, value) in object { add(value, at: "\(path).\(key)") }
        case let list as [Any]:
            add(value: "\(list.count) items", at: path)
            for value in list { add(value, at: path + "[]") }
        default:
            add(value: "\(json)", at: path)
        }
    }
}
