import AppKit

/// Display only. The session keeps the exact response for copy and replacement.
@MainActor
enum AIMarkdown {
    private typealias Attributes = [NSAttributedString.Key: Any]

    private static func bodyAttributes() -> Attributes {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = AIPanelLayout.lineSpacing
        return [.font: NSFont.preferredFont(forTextStyle: .body), .foregroundColor: NSColor.textColor,
                .paragraphStyle: style]
    }

    static func plain(_ source: String) -> NSAttributedString {
        NSAttributedString(string: source, attributes: bodyAttributes())
    }

    static func render(_ source: String) -> NSAttributedString {
        // Bound main-thread parsing work, never truncate the displayed or copied answer.
        guard source.utf8.count <= 128 * 1024 else { return plain(source) }
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.count <= 2048 else { return plain(source) }
        let body = bodyAttributes()
        let size = NSFont.preferredFont(forTextStyle: .body).pointSize
        let code = NSFont.monospacedSystemFont(ofSize: size - 0.5, weight: .regular)
        let result = NSMutableAttributedString()
        var fence: Substring?
        var firstLine = true
        var index = 0
        var remainingCells = 1024
        result.beginEditing()
        while index < lines.count {
            let line = lines[index]
            index += 1
            if let marker = line.prefixMatch(of: /[ ]{0,3}(`{3,}|~{3,})/) {
                let suffix = line[marker.range.upperBound...]
                if let open = fence {
                    if marker.1.hasPrefix(open), suffix.allSatisfy(\.isWhitespace) {
                        fence = nil
                        continue
                    }
                } else if !suffix.contains("`") {
                    fence = marker.1
                    continue
                }
            }
            if !firstLine { result.append(NSAttributedString(string: "\n", attributes: body)) }
            firstLine = false
            var attributes = body
            if fence != nil {
                attributes[.font] = code
                attributes[.backgroundColor] = NSColor.quaternaryLabelColor
                result.append(NSAttributedString(string: String(line), attributes: attributes))
                continue
            }
            if line.contains("|"), index < lines.count, lines[index].contains("-"),
               let end = appendTable(in: lines, at: index - 1, to: result, base: body, code: code,
                                     remainingCells: &remainingCells) {
                index = end
                continue
            }

            // Preserve literal line breaks, indentation and list numbering from the answer.
            var content = line
            var prefix = ""
            if let quote = content.prefixMatch(of: /[ ]{0,3}>[ \t]?/) {
                prefix = "│  "
                attributes[.foregroundColor] = NSColor.secondaryLabelColor
                content = content[quote.range.upperBound...]
            }
            if let heading = content.prefixMatch(of: /[ ]{0,3}(#{1,6})[ \t]+/) {
                let extra = CGFloat(max(1, 4 - heading.1.count))
                attributes[.font] = NSFont.systemFont(ofSize: size + extra, weight: .semibold)
                content = content[heading.range.upperBound...]
            } else if let item = content.prefixMatch(of: /([ \t]*)([-+*]|[0-9]{1,9}[.)])[ \t]+/) {
                prefix += item.1 + (item.2.count == 1 ? "•  " : "\(item.2)  ")
                content = content[item.range.upperBound...]
            }
            if !prefix.isEmpty {
                let style = NSMutableParagraphStyle()
                style.lineSpacing = AIPanelLayout.lineSpacing
                style.headIndent = min(96, (prefix as NSString).size(withAttributes: attributes).width)
                attributes[.paragraphStyle] = style
                result.append(NSAttributedString(string: prefix, attributes: attributes))
            }
            appendInline(String(content), to: result, base: attributes, code: code)
        }
        result.endEditing()
        return result.length == 0 ? plain(source) : result
    }

    /// Split only unescaped pipes outside inline code. Keep interior blank cells in place.
    private static func tableRow(_ line: Substring) -> [String]? {
        guard line.contains("|"), !line.hasPrefix("    "), !line.hasPrefix("\t"),
              line.prefixMatch(of: /[ ]{0,3}(`{3,}|~{3,})/) == nil else { return nil }
        func cell(_ value: Substring) -> String {
            value.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"\|"#, with: "|")
        }
        var cells: [String] = []
        var start = line.startIndex
        var ticks = 0
        for token in line.matches(of: /\\.|`+|\|/) {
            if token.output.first == "`" {
                if ticks == 0 { ticks = token.output.count }
                else if ticks == token.output.count { ticks = 0 }
            } else if token.output == "|", ticks == 0 {
                cells.append(cell(line[start..<token.range.lowerBound]))
                start = token.range.upperBound
            }
        }
        guard !cells.isEmpty else { return nil }
        if cells.first == "" { cells.removeFirst() }
        let last = cell(line[start...])
        if !last.isEmpty { cells.append(last) }
        return cells
    }

    private static func appendTable(in lines: [Substring], at start: Int, to result: NSMutableAttributedString,
                                    base: Attributes, code: NSFont, remainingCells: inout Int) -> Int? {
        guard let divider = tableRow(lines[start + 1]), !divider.isEmpty, divider.count <= remainingCells,
              divider.allSatisfy({ $0.wholeMatch(of: /:?-+:?/) != nil }),
              let header = tableRow(lines[start]), header.count == divider.count else { return nil }
        var rows = [header]
        var end = start + 2
        while end < lines.count, let row = tableRow(lines[end]), row.count == header.count {
            // Bound both cell formatting and the cost of repeating labels in a wide table.
            guard (rows.count + 1) * header.count <= remainingCells,
                  rows.count * lines[start].utf8.count <= 128 * 1024 else { return nil }
            rows.append(row)
            end += 1
        }
        remainingCells -= rows.count * header.count

        var title = base
        title[.font] = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .semibold)
        let formatted = rows.enumerated().map { index, row in
            row.map { text in
                let cell = NSMutableAttributedString()
                appendInline(text.isEmpty ? "—" : text, to: cell, base: index == 0 ? title : base, code: code)
                return cell
            }
        }

        // Reserve room for the last column to wrap under its own heading on a compact panel.
        let style = NSMutableParagraphStyle()
        style.lineSpacing = AIPanelLayout.lineSpacing
        style.paragraphSpacing = 3
        var offset: CGFloat = 0
        style.tabStops = header.indices.dropLast().map { column in
            let width = formatted.reduce(CGFloat.zero) { max($0, $1[column].size().width) }
            offset += ceil(width) + 18
            return NSTextTab(textAlignment: .left, location: offset)
        }
        let wide = offset > AIPanelLayout.width - 48 - 104
        let repeatLabels = wide && rows.count > 1
        if !wide { style.headIndent = offset }
        let separator = NSAttributedString(string: wide ? "   ·   " : "\t", attributes: base)
        let space = NSAttributedString(string: "\u{00a0}", attributes: base)
        let location = result.length
        for (index, row) in formatted.dropFirst(repeatLabels ? 1 : 0).enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n", attributes: base)) }
            for (column, value) in row.enumerated() {
                if column > 0 { result.append(separator) }
                if repeatLabels {
                    result.append(formatted[0][column])
                    result.append(space)
                }
                result.append(value)
            }
        }
        result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: location, length: result.length - location))
        return end
    }

    private static func appendInline(_ text: String, to result: NSMutableAttributedString,
                                     base: Attributes, code: NSFont) {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard text.contains(where: { "*_`~[".contains($0) }),
              let parsed = try? AttributedString(markdown: normalizeLabel(text), options: options),
              !parsed.characters.isEmpty else {
            result.append(NSAttributedString(string: text, attributes: base))
            return
        }
        // Only map typography. Never install links, HTML or attachments from model output.
        for run in parsed.runs {
            var attributes = base
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.code) {
                attributes[.font] = code
                attributes[.backgroundColor] = NSColor.quaternaryLabelColor
            } else if let font = base[.font] as? NSFont {
                if intent.contains(.stronglyEmphasized) {
                    attributes[.font] = NSFont.systemFont(ofSize: font.pointSize, weight: .bold)
                }
                if intent.contains(.emphasized) { attributes[.obliqueness] = 0.16 }
            }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
    }

    /// CommonMark leaves **目标：**改进… literal when punctuation touches the next word.
    private static func normalizeLabel(_ text: String) -> String {
        guard let label = text.prefixMatch(of: /\*\*([^*`]{1,40})([：:])\*\*(?=\w)/) else { return text }
        return "**\(label.1)**\(label.2)" + text[label.range.upperBound...]
    }
}
