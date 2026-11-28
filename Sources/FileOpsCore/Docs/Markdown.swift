import Foundation

/// A small CommonMark-ish parser: headings, paragraphs, lists, quotes, fenced code, tables, rules,
/// and inline **bold**, *italic*, `code` and [links](url). Images are skipped (they may be remote).
public enum MarkdownReader {
    public static func parse(_ text: String, title: String) -> Doc {
        var doc = Doc(title: title)
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var i = 0
        var para: [String] = []
        func flush() {
            if !para.isEmpty { doc.blocks.append(.paragraph(inline(para.joined(separator: " ")))); para = [] }
        }
        while i < lines.count {
            let line = lines[i]
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { flush(); i += 1; continue }
            if t.hasPrefix("```") || t.hasPrefix("~~~") {
                flush()
                let fence = String(t.prefix(3))
                var code: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(fence) { code.append(lines[i]); i += 1 }
                doc.blocks.append(.code(code.joined(separator: "\n")))
                i += 1; continue
            }
            if let m = t.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flush()
                let level = t[m].filter { $0 == "#" }.count
                let content = String(t[m.upperBound...]).replacingOccurrences(of: #"\s+#+\s*$"#, with: "", options: .regularExpression)
                doc.blocks.append(.heading(level, inline(content)))
                i += 1; continue
            }
            if t.range(of: #"^([-*_])(\s*\1){2,}$"#, options: .regularExpression) != nil { flush(); doc.blocks.append(.pageBreak); i += 1; continue }
            // Setext headings.
            if i + 1 < lines.count, !para.isEmpty || true, lines[i + 1].range(of: #"^\s*(=+|-+)\s*$"#, options: .regularExpression) != nil, para.isEmpty {
                let level = lines[i + 1].contains("=") ? 1 : 2
                doc.blocks.append(.heading(level, inline(t)))
                i += 2; continue
            }
            if t.hasPrefix(">") {
                flush()
                var q: [String] = []
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    q.append(lines[i].trimmingCharacters(in: .whitespaces).dropFirst().trimmingCharacters(in: .whitespaces)); i += 1
                }
                doc.blocks.append(.quote(inline(q.joined(separator: " "))))
                continue
            }
            if t.hasPrefix("|"), i + 1 < lines.count, lines[i + 1].range(of: #"^\s*\|?\s*:?-{2,}"#, options: .regularExpression) != nil {
                flush()
                var rows: [[String]] = [cells(t)]
                i += 2
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("|") { rows.append(cells(lines[i])); i += 1 }
                doc.blocks.append(.table(rows))
                continue
            }
            let bullet = #"^\s*([-*+]|\d{1,9}[.)])\s+"#
            if line.range(of: bullet, options: .regularExpression) != nil {
                flush()
                let ordered = t.first?.isNumber == true
                var items: [[Run]] = []
                while i < lines.count, let m = lines[i].range(of: bullet, options: .regularExpression), (lines[i].trimmingCharacters(in: .whitespaces).first?.isNumber == true) == ordered {
                    var item = String(lines[i][m.upperBound...])
                    item = item.replacingOccurrences(of: #"^\[[ xX]\]\s+"#, with: "", options: .regularExpression)
                    i += 1
                    // Continuation lines (indented, not a new bullet).
                    while i < lines.count, lines[i].hasPrefix("  "), lines[i].range(of: bullet, options: .regularExpression) == nil,
                          !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                        item += " " + lines[i].trimmingCharacters(in: .whitespaces); i += 1
                    }
                    items.append(inline(item))
                }
                doc.blocks.append(.list(ordered: ordered, items: items))
                continue
            }
            para.append(t)
            i += 1
        }
        flush()
        return doc
    }

    static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "\\", with: "") }
    }

    /// Inline spans. Tokenises once, left to right.
    public static func inline(_ s: String) -> [Run] {
        var runs: [Run] = []
        var buf = ""
        var bold = false, italic = false
        let chars = Array(s)
        var i = 0
        func emit() { if !buf.isEmpty { runs.append(Run(buf, bold: bold, italic: italic)); buf = "" } }
        while i < chars.count {
            let c = chars[i]
            if c == "\\", i + 1 < chars.count { buf.append(chars[i + 1]); i += 2; continue }
            if c == "`", let end = chars[(i + 1)...].firstIndex(of: "`") {
                emit(); runs.append(Run(String(chars[(i + 1)..<end]), mono: true)); i = end + 1; continue
            }
            if c == "!" && i + 1 < chars.count && chars[i + 1] == "[", let close = chars[(i + 2)...].firstIndex(of: "]"),
               close + 1 < chars.count, chars[close + 1] == "(", let paren = chars[(close + 2)...].firstIndex(of: ")") {
                // Image: keep alt text only (never fetch).
                buf += String(chars[(i + 2)..<close]); i = paren + 1; continue
            }
            if c == "[", let close = chars[(i + 1)...].firstIndex(of: "]"), close + 1 < chars.count, chars[close + 1] == "(",
               let paren = chars[(close + 2)...].firstIndex(of: ")") {
                emit()
                runs.append(Run(String(chars[(i + 1)..<close]), bold: bold, italic: italic, link: String(chars[(close + 2)..<paren])))
                i = paren + 1; continue
            }
            if (c == "*" || c == "_"), i + 1 < chars.count, chars[i + 1] == c { emit(); bold.toggle(); i += 2; continue }
            if c == "*" || (c == "_" && (i == 0 || !chars[i - 1].isLetter)) { emit(); italic.toggle(); i += 1; continue }
            buf.append(c); i += 1
        }
        emit()
        return runs
    }
}
