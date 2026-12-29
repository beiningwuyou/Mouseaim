import AppKit
import XCTest
@testable import MacMouseApp

@MainActor
final class AIMarkdownTableTests: XCTestCase {
    func testTableSharesColumnStopsAndKeepsSurroundingMarkdown() async throws {
        let source = """
        ## 对比
        | 名称 | 时间 | 备注 |
        | :--- | ---: | :---: |
        | **预览** | 3 秒 | |
        | 复制 | 1 秒 | [详情](file:///tmp/example) |
        - 完成
        """
        let output = AIMarkdown.render(source)
        XCTAssertEqual(output.string, "对比\n名称\t时间\t备注\n预览\t3 秒\t—\n复制\t1 秒\t详情\n•  完成")
        let header = try XCTUnwrap(output.string.range(of: "名称")).lowerBound.utf16Offset(in: output.string)
        let row = try XCTUnwrap(output.string.range(of: "复制")).lowerBound.utf16Offset(in: output.string)
        let first = try XCTUnwrap(output.attribute(.paragraphStyle, at: header, effectiveRange: nil) as? NSParagraphStyle)
        let last = try XCTUnwrap(output.attribute(.paragraphStyle, at: row, effectiveRange: nil) as? NSParagraphStyle)
        XCTAssertEqual(first.tabStops.count, 2)
        XCTAssertEqual(first.tabStops, last.tabStops)
        XCTAssertEqual(last.headIndent, last.tabStops.last?.location)
        let link = try XCTUnwrap(output.string.range(of: "详情")).lowerBound.utf16Offset(in: output.string)
        XCTAssertNil(output.attribute(.link, at: link, effectiveRange: nil))
    }

    func testOptionalOuterPipesEscapesAndCode() async throws {
        let output = AIMarkdown.render("输入 | 操作\n--- | ---\na\\|b | `x | y`\n中文 | `x\\|y`")
        XCTAssertEqual(output.string, "输入\t操作\na|b\tx | y\n中文\tx|y")
        let code = try XCTUnwrap(output.string.range(of: "x | y")).lowerBound.utf16Offset(in: output.string)
        let font = try XCTUnwrap(output.attribute(.font, at: code, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(font.isFixedPitch)
    }

    func testWideRowsKeepLabelsNextToEachValue() async {
        let long = String(repeating: "长文", count: 30)
        let output = AIMarkdown.render("内容 | 数量\n--- | ---\n\(long) | 5\n短文 | 2")
        XCTAssertEqual(output.string, "内容\u{00a0}\(long)   ·   数量\u{00a0}5\n内容\u{00a0}短文   ·   数量\u{00a0}2")
    }

    func testOrdinaryPipesMalformedDividersAndCodeStayLiteral() async {
        for source in ["ls | sort\n---", "A | B\n--- | 非分隔符", "A | B\n--- | --- | ---",
                       "a\\|b\n--- | ---", "    A | B\n    --- | ---"] {
            XCTAssertEqual(AIMarkdown.render(source).string, source)
        }
        let table = "| A | B |\n| --- | --- |\n| 1 | 2 |"
        XCTAssertEqual(AIMarkdown.render("~~~md\n\(table)\n~~~").string, table)
        XCTAssertEqual(AIMarkdown.render("A | B\n--- | ---\n```sh\nls | sort\n```").string, "A\tB\nls | sort")
    }

    func testOversizedTableKeepsEveryRowWithoutPartialFormatting() async {
        let source = "A | B\n--- | ---\n" + String(repeating: "1 | 2\n", count: 600)
        XCTAssertEqual(AIMarkdown.render(source).string, source)
    }

    func testStreamingIsLiteralAndCopyKeepsOriginalTable() async {
        let source = "| A | B |\n| --- | --- |\n| 1 | 2 |"
        let output = NSMutableAttributedString()
        var preview = AIResultText()
        XCTAssertTrue(preview.update(source, streaming: true, in: output))
        XCTAssertEqual(output.string, source)
        XCTAssertTrue(preview.update(source, streaming: false, in: output))
        XCTAssertEqual(output.string, "A\tB\n1\t2")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        session.result = source
        session.copy()
        XCTAssertEqual(board.string(forType: .string), source)
    }
}
