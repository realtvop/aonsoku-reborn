import AonsokuCoreGenerated
import Foundation

/// Workflow YAML the editor starts a new file from or copies. The device has
/// no YAML library: a copy only has its top-level `id:` line rewritten, so the
/// rest keeps its text and comments, and the server checks the result.
public enum CompanionWorkflowYAML {
    /// A name the server accepts for a new custom file.
    public static func isValidNewFileName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]{0,99}\.ya?ml$"#, options: .regularExpression) != nil
    }

    /// The file name without its `.yml` / `.yaml` extension.
    public static func stem(of name: String) -> String {
        for suffix in [".yaml", ".yml"] where name.lowercased().hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return name
    }

    /// The extension a copy of `name` keeps: `.yaml` or `.yml`.
    public static func fileExtension(of name: String) -> String {
        name.lowercased().hasSuffix(".yaml") ? ".yaml" : ".yml"
    }

    /// A stem a new file name can start from: what a new name may not hold
    /// becomes `-`.
    public static func fileStem(from text: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let mapped = String(text.map { allowed.contains($0) ? $0 : "-" })
        let trimmed = mapped.drop { !$0.isASCII || !($0.isLetter || $0.isNumber) }
        return trimmed.isEmpty ? "workflow" : String(trimmed.prefix(90))
    }

    /// A workflow id made from a file name: `My.Flow.yml` → `my-flow`.
    public static func id(fromFileName name: String) -> String {
        var id = ""
        for character in stem(of: name).lowercased() {
            if character.isASCII, character.isLetter || character.isNumber || character == "_" || character == "-" {
                if id.isEmpty, character == "_" || character == "-" { continue }
                id.append(character)
            } else if !id.isEmpty, id.last != "-" {
                id.append("-")
            }
        }
        while id.last == "-" { id.removeLast() }
        return id.isEmpty ? "workflow" : String(id.prefix(64))
    }

    /// `base` when it is free, otherwise `base-2`, `base-3`…
    public static func unique(_ base: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(base) else { return base }
        var number = 2
        while isTaken("\(base)-\(number)") { number += 1 }
        return "\(base)-\(number)"
    }

    /// The YAML with its top-level `id:` set to `id`, keeping a comment after
    /// it; added at the top when the YAML has none.
    public static func replacingId(in yaml: String, with id: String) -> String {
        var lines = yaml.components(separatedBy: "\n")
        let value = scalar(id)
        if let index = lines.firstIndex(where: isTopLevelId) {
            let line = lines[index]
            let carriage = line.hasSuffix("\r")
            let body = carriage ? String(line.dropLast()) : line
            let comment = trailingComment(String(body.dropFirst(3)))
            lines[index] = "id: \(value)" + (comment.map { " \($0)" } ?? "") + (carriage ? "\r" : "")
        } else {
            // After the directives and the document start, if any.
            let start = lines.firstIndex { line in
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                return !trimmed.hasPrefix("%") && trimmed != "---"
            } ?? lines.count
            lines.insert("id: \(value)", at: start)
        }
        return lines.joined(separator: "\n")
    }

    /// A small workflow to start from: one `url` input and one step, the
    /// first provider that downloads when the server has one.
    public static func template(id: String, name: String, stepTypes: [CompanionWorkflowStepType]) -> String {
        var lines = [
            "id: \(scalar(id))",
            "name: \(scalar(name))",
            "version: 1",
            "",
            "inputs:",
            "  url:",
            "    type: string",
            "    required: true",
            "",
            "steps:",
        ]
        if let provider = stepTypes.first(where: { $0.kind == .provider }) {
            lines += [
                "  - id: fetch",
                "    uses: \(provider.uses)",
                "    with:",
                #"      url: "${{ inputs.url }}""#,
            ]
        } else {
            lines += [
                "  - id: step",
                "    uses: \(stepTypes.first?.uses ?? "builtin/metadata-normalize")",
            ]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// A YAML scalar: plain when it reads back as the same string,
    /// otherwise double-quoted.
    static func scalar(_ text: String) -> String {
        let keywords: Set<String> = ["true", "false", "null", "yes", "no", "on", "off", "y", "n"]
        if text.range(of: #"^[A-Za-z][A-Za-z0-9 ._-]*$"#, options: .regularExpression) != nil,
           !text.hasSuffix(" "), !keywords.contains(text.lowercased()) {
            return text
        }
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\t", with: "\\t")
        return "\"\(escaped)\""
    }

    private static func isTopLevelId(_ line: String) -> Bool {
        guard line.hasPrefix("id:") else { return false }
        let rest = line.dropFirst(3)
        return rest.isEmpty || rest.first == " " || rest.first == "\t" || rest.first == "\r"
    }

    /// The comment (`# …`) after a value, if any: a `#` at the start or after
    /// a space or tab, outside quotes.
    private static func trailingComment(_ rest: String) -> String? {
        let value = Substring(rest).drop { $0 == " " || $0 == "\t" }
        var index = value.startIndex
        var previous: Character = " "
        if let quote = value.first, quote == "\"" || quote == "'" {
            index = value.index(after: index)
            while index < value.endIndex {
                let character = value[index]
                let next = value.index(after: index)
                if quote == "\"", character == "\\" {
                    index = next < value.endIndex ? value.index(after: next) : next
                    continue
                }
                if character == quote {
                    // `''` is a quote inside a single-quoted value.
                    if quote == "'", next < value.endIndex, value[next] == "'" {
                        index = value.index(after: next)
                        continue
                    }
                    index = next
                    previous = quote
                    break
                }
                index = next
            }
        }
        while index < value.endIndex {
            let character = value[index]
            if character == "#", previous == " " || previous == "\t" {
                return String(value[index...])
            }
            previous = character
            index = value.index(after: index)
        }
        return nil
    }
}
