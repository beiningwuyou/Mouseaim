import Foundation

/// The raw values are stored in ai.json. Titles can change independently.
public enum TextOperation: String, Codable, CaseIterable, Sendable, Identifiable {
    case trimLines, removeBlankLines, uniqueLines, sortLines, joinLines
    case bulletList, numberedList, checklist
    case extractLinks, extractEmails
    case uppercase, lowercase, formatJSON, minifyJSON

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .trimLines: "去掉每行首尾空格"
        case .removeBlankLines: "删除空行"
        case .uniqueLines: "删除重复行"
        case .sortLines: "按行升序排列"
        case .joinLines: "合并为一段"
        case .bulletList: "生成项目列表"
        case .numberedList: "生成编号列表"
        case .checklist: "生成待办清单"
        case .extractLinks: "提取网页链接"
        case .extractEmails: "提取邮箱地址"
        case .uppercase: "转为大写"
        case .lowercase: "转为小写"
        case .formatJSON: "格式化 JSON"
        case .minifyJSON: "压缩 JSON"
        }
    }

    public static let stepRange = 1...8
    public static let inputLimit = 65_536
    public static let outputLimit = 262_144

    public static func apply(_ operations: [TextOperation], to text: String) throws -> String {
        guard stepRange.contains(operations.count) else { throw Failure.stepCount }
        guard text.utf8.count <= inputLimit else { throw Failure.inputSize }
        guard text.contains(where: { !$0.isWhitespace }) else { throw Failure.emptyInput }
        var result = text
        for operation in operations {
            result = try operation.transform(result)
            guard result.utf8.count <= outputLimit else { throw Failure.outputSize }
            guard !result.isEmpty else { throw Failure.noMatches(operation) }
        }
        return result
    }

    enum Failure: LocalizedError, Equatable {
        case stepCount, inputSize, outputSize, emptyInput, invalidJSON, detectionFailed
        case noMatches(TextOperation)

        var errorDescription: String? {
            switch self {
            case .stepCount: "请选择 1 至 8 个处理步骤。"
            case .inputSize: "输入超过 64 KiB，请分段处理。"
            case .outputSize: "处理结果超过 256 KiB，请缩短输入或减少步骤。"
            case .emptyInput: "请先选择或输入文字。"
            case .invalidJSON: "无法解析 JSON，请检查输入格式。"
            case .detectionFailed: "暂时无法识别链接或邮箱地址。"
            case .noMatches(.extractLinks): "没有找到完整的 HTTP 或 HTTPS 链接。"
            case .noMatches(.extractEmails): "没有找到邮箱地址。"
            case .noMatches(let step): "「\(step.title)」没有生成内容。"
            }
        }
    }

    private func transform(_ text: String) throws -> String {
        // Swift treats CRLF as one newline.
        lazy var lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
        lazy var items = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        switch self {
        case .uppercase: return text.uppercased()
        case .lowercase: return text.lowercased()
        case .extractLinks, .extractEmails: return try extract(from: text)
        case .formatJSON, .minifyJSON: return try json(text, pretty: self == .formatJSON)
        case .trimLines:
            return lines.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        case .removeBlankLines:
            return lines.filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
        case .uniqueLines, .sortLines:
            // Don't move a terminal line break to the front when sorting.
            let terminated = lines.last == ""
            if terminated { lines.removeLast() }
            if self == .uniqueLines {
                var seen = Set<String>()
                lines = lines.filter { seen.insert($0).inserted }
            } else {
                lines.sort()
            }
            return lines.joined(separator: "\n") + (terminated ? "\n" : "")
        case .joinLines: return join(items)
        case .bulletList: return items.map { "- \($0)" }.joined(separator: "\n")
        case .numberedList: return items.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n")
        case .checklist: return items.map { "- [ ] \($0)" }.joined(separator: "\n")
        }
    }

    private func join(_ lines: [String]) -> String {
        let punctuation = "。！？、，：；「」『』【】（）《》“”‘’…".unicodeScalars
        var result = ""
        for line in lines {
            if let last = result.unicodeScalars.last, let first = line.unicodeScalars.first,
               !last.properties.isIdeographic, !first.properties.isIdeographic,
               !punctuation.contains(last), !punctuation.contains(first),
               !"([{".unicodeScalars.contains(last), !".,!?;:)]}".unicodeScalars.contains(first) {
                result.append(" ")
            }
            result += line
        }
        return result
    }

    private func extract(from text: String) throws -> String {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            throw Failure.detectionFailed
        }
        // Keep the spelling, Unicode and percent escapes from the source.
        // NSDataDetector can also infer a scheme for a bare domain.
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match -> String? in
            guard let range = Range(match.range, in: text), let url = match.url,
                  let scheme = url.scheme?.lowercased() else { return nil }
            var value = text[range]
            if self == .extractLinks {
                guard ["http", "https"].contains(scheme), url.host()?.isEmpty == false,
                      value.lowercased().hasPrefix(scheme + "://") else { return nil }
            } else {
                guard scheme == "mailto" else { return nil }
                if value.lowercased().hasPrefix("mailto:") {
                    value = value.dropFirst(7).prefix { $0 != "?" && $0 != "#" }
                }
                guard value.contains("@") else { return nil }
            }
            return String(value)
        }.joined(separator: "\n")
    }

    /// Validate with Foundation, then change whitespace only. Re-encoding an
    /// object would collapse duplicate keys and round long numeric literals.
    private func json(_ text: String, pretty: Bool) throws -> String {
        guard !text.utf8.contains(0),
              (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) != nil
        else { throw Failure.invalidJSON }

        var result = ""
        var quoted = false, escaped = false
        var previous: Unicode.Scalar?
        var depth = 0
        for scalar in text.unicodeScalars {
            if quoted {
                if !escaped && scalar == "\"" { quoted = false }
                escaped = !escaped && scalar == "\\"
            } else {
                if scalar.properties.isWhitespace || scalar == "\u{FEFF}" { continue }
                let closing = scalar == "}" || scalar == "]"
                let afterOpen = previous == "{" || previous == "["
                if closing {
                    // JSONSerialization accepts trailing commas.
                    guard previous != ",", depth > 0 else { throw Failure.invalidJSON }
                    depth -= 1
                }
                if pretty {
                    if previous == ":" {
                        result.append(" ")
                    } else if previous == "," || closing != afterOpen {
                        result.append("\n")
                        result += String(repeating: "  ", count: depth)
                    }
                }
                if scalar == "{" || scalar == "[" { depth += 1 }
                quoted = scalar == "\""
            }
            result.unicodeScalars.append(scalar)
            guard result.utf8.count <= Self.outputLimit else { throw Failure.outputSize }
            previous = scalar
        }
        return result
    }
}
