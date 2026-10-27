import Foundation
import Yams

struct FileFormatError: LocalizedError {
    let errorDescription: String?

    init(_ message: String) {
        errorDescription = message
    }
}

/// Reading values out of a parsed YAML node, tolerant of the small variations people write by hand.
extension Node {
    func value(_ key: String) -> Node? { mapping?[key] }

    func text(_ key: String) -> String? {
        guard let node = value(key), node.mapping == nil, node.sequence == nil else { return nil }
        let string = node.string ?? ""
        return string.isEmpty ? nil : string
    }

    func integer(_ key: String) -> Int? { text(key).flatMap { Int($0) } }

    func double(_ key: String) -> Double? { text(key).flatMap { Double($0) } }

    func flag(_ key: String) -> Bool? {
        guard let text = text(key)?.lowercased() else { return nil }
        if ["true", "yes", "on"].contains(text) { return true }
        if ["false", "no", "off"].contains(text) { return false }
        return nil
    }

    /// A YAML list, or a comma-separated string ("Read, Grep, Glob").
    func list(_ key: String) -> [String]? {
        guard let node = value(key) else { return nil }
        return Node.listValues(node)
    }

    static func listValues(_ node: Node) -> [String] {
        if let sequence = node.sequence { return sequence.compactMap { $0.string }.filter { !$0.isEmpty } }
        return (node.string ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// An ordered `name: value` mapping.
    func pairs(_ key: String) -> [NamedValue] {
        guard let mapping = value(key)?.mapping else { return [] }
        return mapping.compactMap { key, value in
            guard let name = key.string, let text = value.string else { return nil }
            return NamedValue(name: name, value: text)
        }
    }
}

enum YAML {
    static func parse(_ text: String, file: String) throws -> Node {
        do {
            guard let node = try Yams.compose(yaml: text) else { throw FileFormatError("\(file) is empty") }
            return node
        } catch let error as FileFormatError {
            throw error
        } catch {
            throw FileFormatError("\(file) isn't valid YAML: \(error)")
        }
    }

    /// A scalar written so YAML reads it back as exactly this string, in block or flow context.
    static func scalar(_ value: String) -> String {
        if value.isEmpty { return "\"\"" }
        let reserved: Set<String> = ["true", "false", "yes", "no", "on", "off", "null", "~", "y", "n"]
        let plainCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " _-./()+@~"))
        let isPlain = value.unicodeScalars.allSatisfy { plainCharacters.contains($0) && $0.isASCII }
            && !value.hasPrefix(" ") && !value.hasSuffix(" ") && !value.hasPrefix("-")
            && !value.hasPrefix("~ ") && !reserved.contains(value.lowercased())
            && Double(value) == nil
        if isPlain { return value }
        var escaped = ""
        for character in value {
            switch character {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n": escaped += "\\n"
            case "\t": escaped += "\\t"
            default: escaped.append(character)
            }
        }
        return "\"\(escaped)\""
    }

    static func list(_ values: [String]) -> String {
        "[" + values.map(scalar).joined(separator: ", ") + "]"
    }

    static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}

/// Builds YAML text line by line, so saved files stay readable and keep a stable order.
struct YAMLWriter {
    private(set) var text = ""

    mutating func comment(_ line: String) {
        text += "# \(line)\n"
    }

    mutating func blank() {
        text += "\n"
    }

    mutating func raw(_ line: String, indent: Int = 0) {
        text += String(repeating: "  ", count: indent) + line + "\n"
    }

    mutating func field(_ key: String, _ value: String?, indent: Int = 0) {
        guard let value, !value.isEmpty else { return }
        if value.contains("\n") {
            block(key, value, indent: indent)
        } else {
            raw("\(key): \(YAML.scalar(value))", indent: indent)
        }
    }

    mutating func field(_ key: String, _ value: Int?, indent: Int = 0) {
        guard let value else { return }
        raw("\(key): \(value)", indent: indent)
    }

    mutating func list(_ key: String, _ values: [String]?, indent: Int = 0) {
        guard let values, !values.isEmpty else { return }
        raw("\(key): \(YAML.list(values))", indent: indent)
    }

    /// A literal block (`|`), which keeps line breaks and needs no escaping.
    mutating func block(_ key: String, _ value: String, indent: Int = 0) {
        let lines = value.components(separatedBy: "\n")
        // A first line starting with a space would be read as an indentation indicator.
        guard !(lines.first?.hasPrefix(" ") ?? false) else {
            raw("\(key): \(YAML.scalar(value))", indent: indent)
            return
        }
        let chomping = value.hasSuffix("\n") ? "|" : "|-"
        raw("\(key): \(chomping)", indent: indent)
        let body = value.hasSuffix("\n") ? lines.dropLast() : lines[...]
        for line in body {
            text += line.isEmpty ? "\n" : String(repeating: "  ", count: indent + 1) + line + "\n"
        }
    }

    /// `{ a: 1, b: two }`
    static func flow(_ pairs: [(String, String)]) -> String {
        "{ " + pairs.map { "\($0.0): \($0.1)" }.joined(separator: ", ") + " }"
    }
}

/// `---` YAML front matter followed by a Markdown body, as in Claude Code agent files.
enum Frontmatter {
    static func split(_ text: String) -> (header: String, body: String)? {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") else { return nil }
        let rest = normalized.dropFirst(4)
        guard let close = rest.range(of: "\n---\n") ?? (rest.hasSuffix("\n---") ? rest.range(of: "\n---", options: .backwards) : nil) else {
            return nil
        }
        let header = String(rest[rest.startIndex..<close.lowerBound]) + "\n"
        let body = String(rest[close.upperBound...])
        return (header, body.hasPrefix("\n") ? String(body.dropFirst()) : body)
    }

    static func join(header: String, body: String) -> String {
        "---\n" + header + "---\n\n" + body + (body.hasSuffix("\n") ? "" : "\n")
    }
}
