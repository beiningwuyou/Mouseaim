import AppKit
import MacMouseCore
import SwiftUI
import XCTest
@testable import MacMouseApp

@MainActor
final class AIFileSelectionTests: XCTestCase {
    private let finder = "com.apple.finder"
    private let file = AIFileInput(name: "README.md", text: "# 交付计划\n周四交付第一版。\n验收时间待定。")

    private func workspace() -> AIWorkspace {
        AIWorkspace(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                    live: false)
    }

    func testFinderSearchAndRenameDoNotUseBackgroundFileSelection() async throws {
        for role in [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole] {
            XCTAssertEqual(try AITextBridge.finderFocus(role: role, subrole: nil, editable: false), .text)
        }
        XCTAssertEqual(try AITextBridge.finderFocus(role: kAXGroupRole, subrole: nil, editable: true), .text)
        for role in [kAXTableRole, kAXListRole, kAXOutlineRole, kAXGridRole, kAXBrowserRole] {
            XCTAssertEqual(try AITextBridge.finderFocus(role: role, subrole: nil, editable: false), .files)
        }
        XCTAssertThrowsError(try AITextBridge.finderFocus(role: kAXListRole, subrole: "AXSourceList", editable: false))
        XCTAssertThrowsError(try AITextBridge.finderFocus(role: kAXButtonRole, subrole: nil, editable: false))
        let menu = QuickSkillMenu().makeMenu(settings: AISettings(), config: .default, localOnly: false, finder: true)
        XCTAssertTrue(menu.items.contains { $0.title.contains("所选文件正文") })
    }

    func testExclusionBeforeAndDuringReadBlocksFileBody() async {
        let ai = workspace()
        defer { ai.shutdown() }
        for excluded in [true, false] {
            ai.privacy.setExcluded(finder, scope: .selection, enabled: excluded)
            let session = AISession()
            session.stageOrganizer(AISkill.defaults[1], in: ai)
            await withCheckedContinuation { done in
                session.readSelection(app: finder, read: { [self] in
                    XCTAssertFalse(excluded)
                    ai.privacy.setExcluded(finder, scope: .selection, enabled: true)
                    return .file(file)
                }) { done.resume() }
            }
            XCTAssertTrue(session.input.isEmpty)
            XCTAssertNil(session.fileName)
            XCTAssertFalse(session.canReplace)
            XCTAssertTrue(session.feedback?.contains("禁止") == true)
        }
    }

    func testFileReviewUsesBodyOnlyAndRechecksExclusion() async {
        let ai = workspace()
        defer { ai.shutdown() }
        var skill = AISkill.defaults[1]
        skill.sendMode = .confirm
        let session = AISession()
        session.stageOrganizer(skill, in: ai)
        await withCheckedContinuation { done in
            session.readSelection(app: finder, read: { [file] in .file(file) }) { done.resume() }
        }
        let point = AIPoint(id: "codex", name: "Fixture", path: "/missing")
        session.run(using: point)
        XCTAssertEqual(session.review?.prompt, skill.prompt(with: file.text))
        XCTAssertFalse(session.canReplace)
        ai.privacy.setExcluded(finder, scope: .selection, enabled: true)
        session.confirmSend()
        XCTAssertTrue(session.input.isEmpty)
        XCTAssertNil(session.fileName)
        XCTAssertNil(session.review)
        XCTAssertFalse(session.running)
        XCTAssertTrue(session.feedback?.contains("禁止") == true)
    }

    func testChangedSelectionAndCancellationNeverSubmit() async throws {
        let ai = workspace()
        defer { ai.shutdown() }
        let session = AISession()
        session.stageOrganizer(AISkill.defaults[1], in: ai)
        await withCheckedContinuation { done in
            session.readSelection(app: finder, read: { throw FinderBasketSelection.Failure.changed }) { done.resume() }
        }
        XCTAssertTrue(session.input.isEmpty)
        XCTAssertTrue(session.feedback?.contains("访达选区") == true)
        let other = AISession()
        other.stageOrganizer(AISkill.defaults[1], in: ai)
        other.readSelection(app: finder, read: { [file] in
            await Task.yield()
            return .file(file)
        }) { XCTFail("A cancelled read cannot submit a turn") }
        other.cancel()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(other.input.isEmpty)
        XCTAssertNil(other.fileName)
        XCTAssertFalse(other.running)
    }

    func testExplicitFilePasteRespectsDraftAndRejectsProtectedRepresentations() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        XCTAssertTrue(item.setString("file:///tmp/README.md", forType: .fileURL))
        XCTAssertTrue(item.setString("private", forType: .init("org.nspasteboard.ConcealedType")))
        XCTAssertTrue(board.writeObjects([item]))
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        session.pasteInput()
        XCTAssertTrue(session.feedback?.contains("受保护") == true)
        XCTAssertTrue(session.input.isEmpty)
        session.editInput("保留这份草稿")
        session.pasteInput()
        XCTAssertEqual(session.input, "保留这份草稿")
        XCTAssertTrue(session.feedback?.contains("草稿") == true)
        XCTAssertFalse(session.running)
    }

    func testPanelShowsDocumentAndKeepsItsEditorBoundToTheSession() async throws {
        let ai = workspace()
        defer { ai.shutdown() }
        let session = AISession()
        session.stageOrganizer(AISkill.defaults[1], in: ai)
        await withCheckedContinuation { done in
            session.readSelection(app: finder, read: { [file] in .file(file) }) { done.resume() }
        }
        let size = AIPanelLayout.size(input: file.text, result: "", feedback: true)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let host = NSHostingView(rootView: AIPanelView(ai: ai, session: session))
        host.sizingOptions = []
        window.contentView = host
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        func editor(in view: NSView) -> AIInputTextView? {
            if let text = view as? AIInputTextView { return text }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        let input = try XCTUnwrap(editor(in: host))
        XCTAssertTrue(input.session === session)
        XCTAssertEqual(input.string, file.text)
        if let path = ProcessInfo.processInfo.environment["MOUSEAIM_FILE_TEST_PREVIEW"] {
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
        }
    }
}
