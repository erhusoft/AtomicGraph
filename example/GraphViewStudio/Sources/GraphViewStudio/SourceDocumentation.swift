import Foundation

struct DocumentedFunction {
    let name: String
    let line: Int
    let documentation: String?
}

struct SourceDocumentation {
    var root: URL

    private static let functionExpression = try! NSRegularExpression(
        pattern: #"^\s*(?:@[A-Za-z_][A-Za-z_0-9]*(?:\([^)]*\))?\s+)*(?:(?:public|open|internal|package|fileprivate|private|static|class|final|override|mutating|nonmutating|nonisolated|distributed|prefix|postfix|infix|required|convenience)\s+)*func\s+(`[^`]+`|[A-Za-z_][A-Za-z_0-9]*|[=+\-*/%<>!&|^~?.]+)\s*(?:<|\()"#
    )

    init(root: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("../AttributeGraph", isDirectory: true)) {
        self.root = root
    }

    func load(path: String) throws -> [DocumentedFunction] {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 3, components[0] == "Sources",
              components[1] == "SwiftAttributeGraph",
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw SourceError.invalidPath
        }
        let sourceRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        let url = sourceRoot.appendingPathComponent(path).resolvingSymlinksInPath()
        guard url.path.hasPrefix(sourceRoot.path + "/") else { throw SourceError.invalidPath }
        return Self.functions(in: try String(contentsOf: url, encoding: .utf8))
    }

    enum SourceError: LocalizedError {
        case invalidPath

        var errorDescription: String? {
            switch self {
            case .invalidPath: return "The catalog contains an invalid source path."
            }
        }
    }

    static func functions(in source: String) -> [DocumentedFunction] {
        var lexer = SourceLineLexer()
        var documentation: [String] = []
        var results: [DocumentedFunction] = []

        for (index, line) in source.components(separatedBy: .newlines).enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if lexer.isInCode, trimmed.hasPrefix("///"), !trimmed.hasPrefix("////") {
                let text = String(trimmed.dropFirst(3))
                documentation.append(text.hasPrefix(" ") ? String(text.dropFirst()) : text)
                continue
            }
            let code = lexer.code(in: line)
            let range = NSRange(code.startIndex..., in: code)
            if let match = functionExpression.firstMatch(in: code, range: range),
               let nameRange = Range(match.range(at: 1), in: code) {
                let doc = documentation.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                results.append(DocumentedFunction(
                    name: String(code[nameRange]),
                    line: index + 1,
                    documentation: doc.isEmpty ? nil : doc
                ))
                documentation.removeAll()
            } else if !trimmed.hasPrefix("@") {
                documentation.removeAll()
            }
        }
        return results
    }
}

private struct SourceLineLexer {
    private var blockDepth = 0
    private var multilineDelimiter: [Character]?
    var isInCode: Bool { blockDepth == 0 && multilineDelimiter == nil }

    mutating func code(in line: String) -> String {
        let chars = Array(line)
        var result = ""
        var index = 0

        func matches(_ text: [Character], at position: Int) -> Bool {
            position + text.count <= chars.count && Array(chars[position..<(position + text.count)]) == text
        }

        while index < chars.count {
            if blockDepth > 0 {
                if matches(["/", "*"], at: index) {
                    blockDepth += 1
                    index += 2
                } else if matches(["*", "/"], at: index) {
                    blockDepth -= 1
                    index += 2
                } else {
                    index += 1
                }
                continue
            }
            if let delimiter = multilineDelimiter {
                if matches(delimiter, at: index) {
                    multilineDelimiter = nil
                    index += delimiter.count
                } else {
                    index += 1
                }
                continue
            }
            if matches(["/", "/"], at: index) { break }
            if matches(["/", "*"], at: index) {
                blockDepth = 1
                index += 2
                result.append(" ")
                continue
            }
            var quote = index
            while quote < chars.count && chars[quote] == "#" { quote += 1 }
            if quote < chars.count && chars[quote] == "\"" {
                let hashes = Array(chars[index..<quote])
                if matches(["\"", "\"", "\""], at: quote) {
                    multilineDelimiter = ["\"", "\"", "\""] + hashes
                    index = quote + 3
                } else {
                    let delimiter: [Character] = ["\""] + hashes
                    index = quote + 1
                    while index < chars.count {
                        if hashes.isEmpty && chars[index] == "\\" {
                            index = min(index + 2, chars.count)
                        } else if matches(delimiter, at: index) {
                            index += delimiter.count
                            break
                        } else {
                            index += 1
                        }
                    }
                }
                result.append(" ")
                continue
            }
            result.append(chars[index])
            index += 1
        }
        return result
    }
}
