import Foundation

/// Shared, answer-free material needed to understand a question or writing task.
struct LearningQuestionContext: Codable, Equatable, Sendable {
    let text: String
    let imageName: String?

    init(text: String, imageName: String? = nil) {
        self.text = text
        self.imageName = imageName
    }

    var isValid: Bool {
        text.utf8.count <= 40_000
            && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || imageName != nil)
            && (imageName.map(Self.isSafeImageName) ?? true)
    }

    static func isSafeImageName(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_-]{0,119}\.(svg|png|jpg|jpeg)$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// SVG originals are retained for provenance. Only their offline raster
    /// derivatives are displayed, so source SVG cannot execute or fetch URLs.
    func rasterImageURL(in bundle: Bundle = .main) -> URL? {
        guard let imageName, Self.isSafeImageName(imageName) else { return nil }
        let source = imageName as NSString
        let name = source.deletingPathExtension
        let ext = source.pathExtension.lowercased() == "svg" ? "png" : source.pathExtension
        return bundle.url(forResource: name, withExtension: ext, subdirectory: "Resources/ContentFigures")
            ?? bundle.url(forResource: name, withExtension: ext, subdirectory: "ContentFigures")
            ?? bundle.url(forResource: name, withExtension: ext)
    }

    var blocks: [LearningContextBlock] {
        let lines = text.components(separatedBy: .newlines)
        var blocks: [LearningContextBlock] = []
        var paragraph: [String] = []
        var index = 0
        func flushParagraph() {
            let value = paragraph.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !value.isEmpty { blocks.append(.text(value)) }
            paragraph.removeAll()
        }
        while index < lines.count {
            if index + 1 < lines.count,
               let headers = Self.tableCells(lines[index]),
               let divider = Self.tableCells(lines[index + 1]),
               headers.count == divider.count,
               divider.allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil }) {
                flushParagraph()
                index += 2
                var rows: [[String]] = []
                while index < lines.count, let cells = Self.tableCells(lines[index]), cells.count == headers.count {
                    rows.append(cells)
                    index += 1
                }
                blocks.append(.table(headers: headers, rows: rows))
            } else {
                paragraph.append(lines[index])
                index += 1
            }
        }
        flushParagraph()
        return blocks
    }

    private static func tableCells(_ line: String) -> [String]? {
        let value = line.trimmingCharacters(in: .whitespaces)
        guard value.hasPrefix("|"), value.hasSuffix("|"), value.count > 2 else { return nil }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for character in value.dropFirst().dropLast() {
            if escaped { current.append(character); escaped = false }
            else if character == "\\" { escaped = true }
            else if character == "|" { cells.append(current.trimmingCharacters(in: .whitespaces)); current = "" }
            else { current.append(character) }
        }
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells.count > 1 ? cells : nil
    }
}

enum LearningContextBlock: Equatable, Sendable {
    case text(String)
    case table(headers: [String], rows: [[String]])
}
