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
        result.beginEditing()
        for line in lines {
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
