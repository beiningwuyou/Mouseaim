import XCTest
@testable import MacMouseCore

final class FinderOperationsAndRenameTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macmouse-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testFinderMenuAvailabilityAcrossAllFourScenes() {
        let pngs = ["IMG_8392.png", "IMG_8393.png"]
        XCTAssertTrue(FinderMenuAvailability.isAvailable(actionID: "new", in: .space, fileNames: []))
        XCTAssertFalse(FinderMenuAvailability.isAvailable(actionID: "filename", in: .space, fileNames: []))
        XCTAssertFalse(FinderMenuAvailability.isAvailable(actionID: "rename", in: .file, fileNames: ["a.png"]))
        XCTAssertTrue(FinderMenuAvailability.isAvailable(actionID: "rename", in: .many, fileNames: pngs))
        XCTAssertTrue(FinderMenuAvailability.isAvailable(actionID: "content", in: .file, fileNames: ["note.md"]))
        XCTAssertFalse(FinderMenuAvailability.isAvailable(actionID: "content", in: .file, fileNames: ["photo.png"]))
    }

    func testQuickNewFileTemplatesAndAntiOverwriteProtection() throws {
        // Create all four supported templates
        let md = try FinderFileOperations.createNewFile(in: tempDir, fileName: "笔记.md", template: .markdown)
        let txt = try FinderFileOperations.createNewFile(in: tempDir, fileName: "备忘.txt", template: .plainText)
        let json = try FinderFileOperations.createNewFile(in: tempDir, fileName: "配置.json", template: .json)
        let csv = try FinderFileOperations.createNewFile(in: tempDir, fileName: "清单.csv", template: .csv)

        XCTAssertEqual(try String(contentsOf: md, encoding: .utf8), "# 标题\n\n")
        XCTAssertEqual(try String(contentsOf: txt, encoding: .utf8), "")
        XCTAssertEqual(try String(contentsOf: json, encoding: .utf8), "{\n  \n}\n")
        XCTAssertEqual(try String(contentsOf: csv, encoding: .utf8), "名称,备注\n")

        // Write custom marker into existing file and verify anti-overwrite refuses both exact & case-variant names
        try "IMPORTANT".write(to: md, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(
            try FinderFileOperations.createNewFile(in: tempDir, fileName: "笔记.md", template: .markdown)
        ) { error in
            XCTAssertEqual(error as? FinderFileOperationError, .fileAlreadyExists("笔记.md"))
        }
        XCTAssertThrowsError(
            try FinderFileOperations.createNewFile(in: tempDir, fileName: "笔记.MD", template: .markdown)
        ) { error in
            XCTAssertEqual(error as? FinderFileOperationError, .fileAlreadyExists("笔记.MD"))
        }
        // Existing content untouched
        XCTAssertEqual(try String(contentsOf: md, encoding: .utf8), "IMPORTANT")

        // Auto-unique option creates "笔记 2.md" safely without touching original
        let second = try FinderFileOperations.createNewFile(in: tempDir, fileName: "笔记.md", template: .markdown, autoUniqueIfExists: true)
        XCTAssertEqual(second.lastPathComponent, "笔记 2.md")

        // Invalid names rejected
        for invalid in ["", "   ", ".", "..", "a/b.txt", "a:b.txt", String(repeating: "a", count: 250) + ".txt"] {
            XCTAssertThrowsError(try FinderFileOperations.createNewFile(in: tempDir, fileName: invalid, template: .plainText))
        }
    }

    func testCopyPathNameStemAndTextContent() throws {
        let file = try FinderFileOperations.createNewFile(in: tempDir, fileName: "report.v1.md", template: .markdown, customContent: "hello macmouse")
        XCTAssertEqual(FinderFileOperations.formatPaths([file]), file.path)
        XCTAssertEqual(FinderFileOperations.formatFileNames([file]), "report.v1.md")
        XCTAssertEqual(FinderFileOperations.formatStems([file]), "report.v1")
        XCTAssertEqual(try FinderFileOperations.readTextContent(of: file), "hello macmouse")
    }

    func testBatchRenameSequencePrefixSuffixReplaceAndUndo() throws {
        let names = ["IMG_8392.png", "IMG_8393.png", "IMG_8394.png"]
        var urls: [URL] = []
        for (idx, n) in names.enumerated() {
            let u = tempDir.appendingPathComponent(n)
            try "data-\(idx)".write(to: u, atomically: true, encoding: .utf8)
            urls.append(u)
        }

        // Sequence rename preserving extensions
        let seqRule = RenameRule(kind: .sequence, base: "项目素材_", start: 1, digits: 3)
        let tx = try BatchRenameEngine.execute(urls: urls, rule: seqRule)
        let renamedURLs = tx.pairs.map { URL(fileURLWithPath: $0.renamedPath) }
        XCTAssertEqual(renamedURLs.map(\.lastPathComponent), ["项目素材_001.png", "项目素材_002.png", "项目素材_003.png"])
        XCTAssertEqual(try String(contentsOf: renamedURLs[0], encoding: .utf8), "data-0")

        // Undo restores all originals cleanly
        try BatchRenameEngine.undo(transaction: tx)
        for (idx, orig) in urls.enumerated() {
            XCTAssertTrue(FileManager.default.fileExists(atPath: orig.path))
            XCTAssertEqual(try String(contentsOf: orig, encoding: .utf8), "data-\(idx)")
        }

        // Prefix + Replace preview checks
        let prefixPreview = BatchRenameEngine.preview(urls: urls, rule: RenameRule(kind: .prefix, base: "2026_"))
        XCTAssertTrue(prefixPreview.isValid)
        XCTAssertEqual(prefixPreview.entries.map(\.newName), ["2026_IMG_8392.png", "2026_IMG_8393.png", "2026_IMG_8394.png"])

        let replacePreview = BatchRenameEngine.preview(urls: urls, rule: RenameRule(kind: .replace, base: "IMG_", replaceWith: "SHOT_"))
        XCTAssertTrue(replacePreview.isValid)
        XCTAssertEqual(replacePreview.entries.map(\.newName), ["SHOT_8392.png", "SHOT_8393.png", "SHOT_8394.png"])
    }

    func testBatchRenameConflictDetectionAndShiftSwapSupport() throws {
        let f1 = tempDir.appendingPathComponent("item_01.txt")
        let f2 = tempDir.appendingPathComponent("item_02.txt")
        let untouched = tempDir.appendingPathComponent("item_03.txt")
        try "one".write(to: f1, atomically: true, encoding: .utf8)
        try "two".write(to: f2, atomically: true, encoding: .utf8)
        try "three".write(to: untouched, atomically: true, encoding: .utf8)

        // Shifting [item_01, item_02] -> [item_02, item_03] collides with untouched item_03
        let conflictPreview = BatchRenameEngine.preview(
            urls: [f1, f2],
            rule: RenameRule(kind: .sequence, base: "item_", start: 2, digits: 2)
        )
        XCTAssertEqual(conflictPreview.validationError, .existingDiskConflict(["item_03.txt"]))

        // Shifting ALL three [item_01, item_02, item_03] -> [item_02, item_03, item_04] succeeds via two-phase rename!
        let tx = try BatchRenameEngine.execute(
            urls: [f1, f2, untouched],
            rule: RenameRule(kind: .sequence, base: "item_", start: 2, digits: 2)
        )
        XCTAssertEqual(tx.pairs.map { URL(fileURLWithPath: $0.renamedPath).lastPathComponent }, ["item_02.txt", "item_03.txt", "item_04.txt"])
        XCTAssertEqual(try String(contentsOf: tempDir.appendingPathComponent("item_02.txt"), encoding: .utf8), "one")
        XCTAssertEqual(try String(contentsOf: tempDir.appendingPathComponent("item_03.txt"), encoding: .utf8), "two")
        XCTAssertEqual(try String(contentsOf: tempDir.appendingPathComponent("item_04.txt"), encoding: .utf8), "three")
    }

    func testBatchRenamePhase2FailureRollsBackAllFilesSafely() throws {
        let names = ["a.txt", "b.txt", "c.txt"]
        let urls = try names.enumerated().map { idx, name -> URL in
            let u = tempDir.appendingPathComponent(name)
            try "payload-\(idx)".write(to: u, atomically: true, encoding: .utf8)
            return u
        }

        let rule = RenameRule(kind: .sequence, base: "renamed_", start: 1, digits: 2)
        XCTAssertThrowsError(
            try BatchRenameEngine.execute(urls: urls, rule: rule, injectFailureAtPhase2Index: 2)
        ) { error in
            guard case BatchRenameExecutionError.failedAndRolledBack(_, let rollbackSucceeded) = error else {
                return XCTFail("Expected failedAndRolledBack, got \(error)")
            }
            XCTAssertTrue(rollbackSucceeded)
        }

        // Verify ALL original files are restored with intact contents and ZERO leftover temp/renamed files!
        let remaining = try FileManager.default.contentsOfDirectory(atPath: tempDir.path).sorted()
        XCTAssertEqual(remaining, names)
        for (idx, u) in urls.enumerated() {
            XCTAssertEqual(try String(contentsOf: u, encoding: .utf8), "payload-\(idx)")
        }
    }
}
