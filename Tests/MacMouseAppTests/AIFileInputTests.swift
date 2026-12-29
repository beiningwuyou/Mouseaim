import Darwin
import Foundation
import XCTest
@testable import MacMouseApp

@MainActor
final class AIFileInputTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func reject(_ urls: [URL], _ reason: AIFileInput.Failure? = nil,
                        file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await AIFileInput.read(urls)
            XCTFail("Unexpected file input", file: file, line: line)
        } catch let failure as AIFileInput.Failure {
            if let reason { XCTAssertEqual(failure, reason, file: file, line: line) }
            XCTAssertFalse(failure.localizedDescription.contains("/"), file: file, line: line)
        } catch {
            XCTFail("Unexpected error type", file: file, line: line)
        }
    }

    func testFinderDocumentReturnsOnlyBasenameAndCompleteBody() async throws {
        let root = try folder()
        let body = "# 发布记录\r\n" + String(repeating: "内容 👩🏽‍💻\n", count: 600) + "  结尾  \n"
        let bytes = Data([0xef, 0xbb, 0xbf]) + Data(body.utf8)
        for name in ["README.md", "README", "示例 #1.MARKDOWN", "a.csv", "a.log", "a.json", "a.yaml", "a.swift"] {
            let file = root.appendingPathComponent(name)
            try bytes.write(to: file)
            let input = try await AIFileInput.read([file])
            XCTAssertEqual(input.name, name)
            XCTAssertTrue(input.text.utf8.elementsEqual(body.utf8))
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testLimitAppliesToBytesAndNeverTruncates() async throws {
        let file = try folder().appendingPathComponent("记录.txt")
        let body = String(repeating: "🐭", count: 16_384)
        try Data(body.utf8).write(to: file)
        let result = try await AIFileInput.read([file])
        XCTAssertEqual(result.text, body)
        try Data((body + "x").utf8).write(to: file)
        await reject([file], .tooLarge)
    }

    func testRejectsMissingMultipleRemoteAndUnsupportedFiles() async throws {
        let root = try folder()
        let file = root.appendingPathComponent("one.txt")
        try Data("正文".utf8).write(to: file)
        await reject([], .selection)
        await reject([file, file], .selection)
        await reject([root.appendingPathComponent("missing.md")], .unavailable)
        await reject([try XCTUnwrap(URL(string: "file://example.invalid/project.txt"))], .localOnly)
        await reject([try XCTUnwrap(URL(string: "https://example.invalid/project.txt"))], .localOnly)
        let pdf = root.appendingPathComponent("one.pdf")
        try Data("plain".utf8).write(to: pdf)
        await reject([pdf], .unsupported)
    }

    func testRejectsBinaryMalformedEmptyAndSensitiveFiles() async throws {
        let root = try folder()
        let file = root.appendingPathComponent("data.md")
        for bytes in [Data(), Data(" \n\t".utf8), Data([0xef, 0xbb, 0xbf])] {
            try bytes.write(to: file)
            await reject([file], .empty)
        }
        for bytes in [Data([65, 0, 66]), Data([65, 0xff]), Data([65, 0x1b]), Data([0xf0, 0x9f, 0x90])] {
            try bytes.write(to: file)
            await reject([file], .unsupported)
        }
        for name in [".env.txt", "credentials.json", "id_rsa.txt", "api-key.yaml"] {
            let protected = root.appendingPathComponent(name)
            try Data("placeholder".utf8).write(to: protected)
            await reject([protected], .protected)
        }
        try Data("-----BEGIN PRIVATE KEY-----".utf8).write(to: file)
        await reject([file], .protected)
    }

    func testRejectsSymlinkedFilesAndParentsHardLinksFoldersAndPipes() async throws {
        let fm = FileManager.default
        let root = try folder()
        let dir = root.appendingPathComponent("folder.md", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        await reject([dir])
        let file = dir.appendingPathComponent("a.txt")
        try Data("文字".utf8).write(to: file)
        let link = root.appendingPathComponent("link.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        await reject([link])
        let parent = root.appendingPathComponent("alias", isDirectory: true)
        try fm.createSymbolicLink(at: parent, withDestinationURL: dir)
        await reject([parent.appendingPathComponent("a.txt")])
        let hard = root.appendingPathComponent("hard.txt")
        try fm.linkItem(at: file, to: hard)
        await reject([hard])
        let pipe = root.appendingPathComponent("pipe.log")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        await reject([pipe])
    }

    func testCancellationTakesPrecedenceOverFileAccess() async {
        let read = Task { @MainActor in try await AIFileInput.read([]) }
        read.cancel()
        do {
            _ = try await read.value
            XCTFail("Should cancel before checking the selection")
        } catch is CancellationError {
        } catch { XCTFail("Expected cancellation") }
    }
}
