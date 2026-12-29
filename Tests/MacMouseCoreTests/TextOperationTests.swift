import XCTest
@testable import MacMouseCore

final class TextOperationTests: XCTestCase {
    func testSavedStepsRetainOrderAndStableIdentifiers() throws {
        let steps: [TextOperation] = [.trimLines, .removeBlankLines, .uniqueLines]
        let data = try JSONEncoder().encode(steps)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"["trimLines","removeBlankLines","uniqueLines"]"#)
        XCTAssertEqual(try JSONDecoder().decode([TextOperation].self, from: data), steps)
        XCTAssertThrowsError(try JSONDecoder().decode([TextOperation].self, from: Data(#"["shell"]"#.utf8)))
        XCTAssertTrue(TextOperation.allCases.allSatisfy { !$0.title.isEmpty && $0.id == $0.rawValue })
    }

    func testPipelineDistinguishesCleaningDeduplicationAndOrdering() throws {
        let raw = "  beta\r\nalpha\t\r\n　\r\nbeta\rBETA\u{2028}alpha\n"
        XCTAssertEqual(try TextOperation.apply([.trimLines], to: raw), "beta\nalpha\n\nbeta\nBETA\nalpha\n")
        XCTAssertEqual(try TextOperation.apply([.removeBlankLines], to: raw), "  beta\nalpha\t\nbeta\nBETA\nalpha")
        let cleanup: [TextOperation] = [.trimLines, .removeBlankLines, .uniqueLines]
        XCTAssertEqual(try TextOperation.apply(cleanup, to: raw), "beta\nalpha\nBETA")
        XCTAssertEqual(try TextOperation.apply(cleanup + [.lowercase], to: raw), "beta\nalpha\nbeta")
        XCTAssertEqual(try TextOperation.apply([.lowercase] + cleanup, to: raw), "beta\nalpha")
        XCTAssertEqual(try TextOperation.apply([.sortLines], to: "z\r\na\r\na\r\n"), "a\na\nz\n")
        XCTAssertEqual(try TextOperation.apply([.uppercase], to: "台北 Straße\r\n☕"), "台北 STRASSE\r\n☕")
    }

    func testParagraphAndMarkdownLists() throws {
        let raw = "　核对预算 \r\n\r\n\t通知同事\n"
        XCTAssertEqual(try TextOperation.apply([.bulletList], to: raw), "- 核对预算\n- 通知同事")
        XCTAssertEqual(try TextOperation.apply([.numberedList], to: raw), "1. 核对预算\n2. 通知同事")
        XCTAssertEqual(try TextOperation.apply([.checklist], to: raw), "- [ ] 核对预算\n- [ ] 通知同事")
        XCTAssertEqual(try TextOperation.apply([.joinLines], to: " 合并\n文段。\n\nNext\nline\n!"), "合并文段。Next line!")
    }

    func testExtractLiteralLinksAndEmailsWithoutFollowingOrInferringLinks() throws {
        let text = """
        链接：https://example.org/path?q=中#top，另见 [资料](http://example.com/doc)。
        Contact: A+b@example.org, mailto:help@example.com?subject=Hello
        https://example.org/path?q=中#top
        example.com ftp://example.com/info
        """
        XCTAssertEqual(try TextOperation.apply([.extractLinks, .uniqueLines], to: text),
                       "https://example.org/path?q=中#top\nhttp://example.com/doc")
        XCTAssertEqual(try TextOperation.apply([.extractEmails], to: text), "A+b@example.org\nhelp@example.com")
        rejects([.extractEmails, .bulletList], "没有邮箱", .noMatches(.extractEmails))
        rejects([.extractLinks], "test@example.org", .noMatches(.extractLinks))
    }

    func testJSONOnlyChangesStructuralWhitespace() throws {
        let compact = #"{"z":2.500e+023,"a":[{},true,null,"\" : \\ , ] "],"z":1234567890123456789012345678901234567890}"#
        let pretty = try TextOperation.apply([.formatJSON], to: compact)
        XCTAssertTrue(pretty.contains("\n  \"a\": [\n    {},\n    true,\n    null,"))
        XCTAssertEqual(try TextOperation.apply([.minifyJSON], to: pretty), compact)
        XCTAssertEqual(try TextOperation.apply([.formatJSON], to: " [ ] "), "[]")
        XCTAssertEqual(try TextOperation.apply([.minifyJSON], to: " \t\" 中 文 \" \n"), "\" 中 文 \"")
        rejects([.formatJSON], "broken", .invalidJSON)
        rejects([.minifyJSON], "[1, ]", .invalidJSON)
    }

    func testLimitsFailWithoutPassingPartialResultsToLaterSteps() throws {
        rejects([], "x", .stepCount)
        rejects(Array(repeating: .uppercase, count: 9), "x", .stepCount)
        rejects([.trimLines], "\r\n　\t ", .emptyInput)
        let maximum = String(repeating: "字", count: 21_845) + "a"
        XCTAssertEqual(try TextOperation.apply(Array(repeating: .lowercase, count: 8), to: maximum), maximum)
        rejects([.trimLines], maximum + " ", .inputSize)
        rejects([.numberedList, .joinLines], String(repeating: "x\n", count: 32_768), .outputSize)
        let nested = String(repeating: "[", count: 400) + "0" + String(repeating: "]", count: 400)
        rejects([.formatJSON, .minifyJSON], nested, .outputSize)
    }

    private func rejects(_ steps: [TextOperation], _ text: String, _ expected: TextOperation.Failure,
                         file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try TextOperation.apply(steps, to: text), file: file, line: line) { error in
            XCTAssertEqual(error as? TextOperation.Failure, expected, file: file, line: line)
            XCTAssertEqual(error.localizedDescription, expected.errorDescription, file: file, line: line)
        }
    }
}
