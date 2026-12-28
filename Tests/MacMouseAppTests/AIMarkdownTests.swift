import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

@MainActor
final class AIMarkdownTests: XCTestCase {
    func testCopyUsesTheUnmodifiedMarkdownResponse() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        let answer = "## 交互\n- **停输** `300 ms` 后查询。"
        session.result = answer
        XCTAssertEqual(AIMarkdown.render(session.result).string, "交互\n•  停输 300 ms 后查询。")
        session.copy()
        XCTAssertEqual(board.string(forType: .string), answer)
    }

    func testHeadingListAndQuotePreserveLineBreaksAndIndentWrappedLines() async throws {
        let output = AIMarkdown.render("## 目标\n\n- **减小**延迟\n2. 查看结果\n> 只读预览")
        XCTAssertEqual(output.string, "目标\n\n•  减小延迟\n2.  查看结果\n│  只读预览")
        let heading = try XCTUnwrap(output.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertGreaterThan(heading.pointSize, NSFont.preferredFont(forTextStyle: .body).pointSize)
        let boldRange = (output.string as NSString).range(of: "减小")
        let bold = try XCTUnwrap(output.attribute(.font, at: boldRange.location, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold))
        for label in ["减小", "查看结果", "只读预览"] {
            let index = (output.string as NSString).range(of: label).location
            let style = try XCTUnwrap(output.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)
            XCTAssertGreaterThan(style.headIndent, 0)
        }
    }

    func testInlineAndFencedCodeAreMonospacedAndLiteral() async throws {
        let output = AIMarkdown.render("运行 `swift test`\n```swift\n  let value = \"**字面量**\"\n# 说明\n```\n完成")
        XCTAssertEqual(output.string, "运行 swift test\n  let value = \"**字面量**\"\n# 说明\n完成")
        for code in ["swift test", "let value", "# 说明"] {
            let index = (output.string as NSString).range(of: code).location
            let font = try XCTUnwrap(output.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(font.isFixedPitch)
        }
    }

    func testPlainInputAndUnsafeLinksRemainInert() async {
        XCTAssertEqual(AIMarkdown.render("**目标：**缩短等待时间").string, "目标：缩短等待时间")
        let text = "🍏 file_name.swift < 3 && a > 2\n\n  可直接显示 & 保留缩进"
        XCTAssertEqual(AIMarkdown.render(text).string, text)
        XCTAssertEqual(AIMarkdown.plain("**输入**").string, "**输入**")
        let links = AIMarkdown.render("[打开](file:///tmp/example) ![图片](https://example.org/logo.png)")
        XCTAssertEqual(links.string, "打开 图片")
        links.enumerateAttributes(in: NSRange(location: 0, length: links.length)) { attributes, _, _ in
            XCTAssertNil(attributes[.link])
            XCTAssertNil(attributes[.attachment])
        }
    }

    func testLongResultRemainsCompleteAndPanelUsesRenderedHeight() async {
        let huge = String(repeating: "**完整**\n", count: 18000)
        XCTAssertEqual(AIMarkdown.render(huge).string, huge)
        let result = String(repeating: "[很短](https://example.org/long-path)\n", count: 6)
        let preview = AIPanelLayout.height(input: "", result: result, expanded: false, feedback: false, width: 200)
        let input = AIPanelLayout.height(input: result, result: "", expanded: false, feedback: false, width: 200)
        XCTAssertLessThan(preview, input)
    }
}
