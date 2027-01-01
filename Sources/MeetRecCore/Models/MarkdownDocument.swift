import Foundation

/// The subset of Markdown that LLM-written minutes use, split into blocks the app can lay out.
public struct MarkdownBlock: Identifiable, Equatable, Sendable {
    public enum Marker: Equatable, Sendable {
        case bullet
        case number(Int)
        case task(isDone: Bool)
    }

    public enum Kind: Equatable, Sendable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case item(marker: Marker, level: Int, text: String)
        case quote(String)
        case code(String)
        case table(header: [String], rows: [[String]])
        case rule
    }

    /// Index of the block's first line in the source.
    public let line: Int
    public var kind: Kind
    public var id: Int { line }
}

public enum MarkdownDocument {
    public static func blocks(in markdown: String) -> [MarkdownBlock] {
        let lines = lines(of: markdown)
        var blocks: [MarkdownBlock] = []
        /// Indentation of each open list level.
        var indents: [Int] = []
        /// Whether the next line may continue the last block.
        var isOpen = false
        var index = 0

        func append(_ kind: MarkdownBlock.Kind, at line: Int, open: Bool = false) {
            if case .item = kind {} else { indents = [] }
            blocks.append(MarkdownBlock(line: line, kind: kind))
            isOpen = open
        }

        while index < lines.count {
            let line = lines[index]
            let start = index
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1

            if trimmed.isEmpty {
                isOpen = false
                continue
            }

            if trimmed.hasPrefix("```") {
                let language = trimmed.drop { $0 == "`" }.trimmingCharacters(in: .whitespaces).lowercased()
                // Models often wrap the whole answer in a Markdown fence; its content is what matters.
                if language == "markdown" || language == "md" { continue }
                let closing = lines[index...].firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }
                // A lone fence is the end of a skipped Markdown fence.
                guard let closing else { continue }
                append(.code(lines[index..<closing].joined(separator: "\n")), at: start)
                index = closing + 1
                continue
            }

            if let match = trimmed.wholeMatch(of: /(#{1,6})\s+(.+?)\s*#*/) {
                append(.heading(level: match.1.count, text: String(match.2)), at: start)
                continue
            }

            if trimmed.wholeMatch(of: /(-\s*){3,}|(\*\s*){3,}|(_\s*){3,}/) != nil {
                append(.rule, at: start)
                continue
            }

            if trimmed.contains("|"), index < lines.count, isTableDelimiter(lines[index]) {
                let header = tableCells(trimmed)
                var rows: [[String]] = []
                index += 1
                while index < lines.count, lines[index].contains("|") {
                    let cells = tableCells(lines[index])
                    rows.append((0..<header.count).map { $0 < cells.count ? cells[$0] : "" })
                    index += 1
                }
                append(.table(header: header, rows: rows), at: start)
                continue
            }

            if let item = listItem(trimmed) {
                let indent = indentation(of: line)
                while let last = indents.last, last > indent { indents.removeLast() }
                if indents.last.map({ $0 < indent }) ?? true { indents.append(indent) }
                append(.item(marker: item.marker, level: indents.count - 1, text: item.text), at: start, open: true)
                continue
            }

            if trimmed.hasPrefix(">") {
                let text = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                if isOpen, case .quote(let previous) = blocks.last?.kind {
                    blocks[blocks.count - 1].kind = .quote(previous + "\n" + text)
                } else {
                    append(.quote(text), at: start, open: true)
                }
                continue
            }

            if isOpen, case .paragraph(let previous) = blocks.last?.kind {
                blocks[blocks.count - 1].kind = .paragraph(previous + "\n" + trimmed)
            } else if isOpen, indentation(of: line) > 0,
                case .item(let marker, let level, let previous) = blocks.last?.kind
            {
                blocks[blocks.count - 1].kind = .item(marker: marker, level: level, text: previous + "\n" + trimmed)
            } else {
                append(.paragraph(trimmed), at: start, open: true)
            }
        }
        return blocks
    }

    /// Checks or unchecks the `- [ ]` item on a line. Returns nil if that line is not a task.
    public static func togglingTask(atLine line: Int, in markdown: String) -> String? {
        var lines = lines(of: markdown)
        guard lines.indices.contains(line),
            case .task(let isDone)? = listItem(lines[line].trimmingCharacters(in: .whitespaces))?.marker,
            let box = lines[line].firstRange(of: /\[[ xX]\]/)
        else { return nil }
        lines[line].replaceSubrange(box, with: isDone ? "[ ]" : "[x]")
        return lines.joined(separator: "\n")
    }

    /// Bold, italic, code and links within one block.
    ///
    /// Bold is matched here rather than by Foundation: CommonMark only accepts `**` next to a space or a letter,
    /// so `**「決定」**です` would keep its marks and can even turn the wrong part bold.
    public static func inline(_ text: String) -> AttributedString {
        let source = text.replacing(/<br\s*\/?>/, with: "\n")
        var result = AttributedString()
        var plainStart = source.startIndex
        var search = source.startIndex
        while let open = nextBoldMark(in: source, from: search) {
            guard let close = nextBoldMark(in: source, from: open.upperBound) else { break }
            let content = source[open.upperBound..<close.lowerBound]
            guard let first = content.first, let last = content.last, !first.isWhitespace, !last.isWhitespace else {
                search = open.upperBound
                continue
            }
            result += parseInline(source[plainStart..<open.lowerBound])
            var bold = parseInline(content)
            for run in bold.runs {
                bold[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(.stronglyEmphasized)
            }
            result += bold
            plainStart = close.upperBound
            search = close.upperBound
        }
        return result + parseInline(source[plainStart...])
    }

    private static func parseInline(_ text: Substring) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: String(text), options: options)) ?? AttributedString(text)
    }

    /// The next `**` that is neither escaped nor inside a code span.
    private static func nextBoldMark(in text: String, from start: String.Index) -> Range<String.Index>? {
        var index = start
        while index < text.endIndex {
            let next = text.index(after: index)
            switch text[index] {
            case "\\" where next < text.endIndex:
                index = text.index(after: next)
            case "`":
                index = text[next...].firstIndex(of: "`").map { text.index(after: $0) } ?? next
            case "*" where next < text.endIndex && text[next] == "*":
                return index..<text.index(after: next)
            default:
                index = next
            }
        }
        return nil
    }

    private static func lines(of markdown: String) -> [String] {
        markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    }

    private static func indentation(of line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    private static func listItem(_ line: String) -> (marker: MarkdownBlock.Marker, text: String)? {
        if let match = line.wholeMatch(of: /[-*+]\s+\[([ xX])\]\s*(.*)/) {
            return (.task(isDone: match.1 != " "), String(match.2))
        }
        if let match = line.wholeMatch(of: /(?:[-*+]\s+|・\s*)(.+)/) {
            return (.bullet, String(match.1))
        }
        if let match = line.wholeMatch(of: /(\d{1,4})[.)]\s+(.+)/), let number = Int(match.1) {
            return (.number(number), String(match.2))
        }
        return nil
    }

    private static func isTableDelimiter(_ line: String) -> Bool {
        line.contains("|") && line.contains("-")
            && line.trimmingCharacters(in: .whitespaces).wholeMatch(of: /\|?(\s*:?-+:?\s*\|?)+/) != nil
    }

    private static func tableCells(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\|", with: "\u{0}")
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") { row.removeLast() }
        return row.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\u{0}", with: "|")
        }
    }
}
