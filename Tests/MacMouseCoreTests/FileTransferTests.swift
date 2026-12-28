import XCTest
@testable import MacMouseCore

final class FileTransferTests: XCTestCase {
    private let manager = FileManager.default
    private var root: URL!
    private var target: URL!

    override func setUpWithError() throws {
        root = manager.temporaryDirectory.appendingPathComponent("macmouse-transfer-\(UUID())", isDirectory: true)
        target = root.appendingPathComponent("目标", isDirectory: true)
        try manager.createDirectory(at: target, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try manager.removeItem(at: root)
    }

    private func file(_ name: String, in directory: URL? = nil, text: String = "original") throws -> URL {
        let url = (directory ?? root).appendingPathComponent(name)
        try text.write(to: url, atomically: false, encoding: .utf8)
        return url
    }

    func testCopyDedupeAndNumberWithinBatchAndAgainstDisk() throws {
        let other = try FinderFileOperations.createNewFolder(in: root, folderName: "另一个目录")
        let a = try file("报告.v1.md")
        let b = try file("报告.v1.md", in: other, text: "other")
        let keep = try file("报告.v1.MD", in: target, text: "keep")
        let plan = try FileTransfer.preview(sources: [a, b, a], to: target, operation: .copy)
        XCTAssertEqual(plan.entries.map(\.destination.lastPathComponent), ["报告.v1 2.md", "报告.v1 3.md"])
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: target.path).count, 1)
        let report = FileTransfer.execute(plan)
        XCTAssertNil(report.undo)
        XCTAssertEqual(report.completed.count, 2)
        XCTAssertEqual(try String(contentsOf: keep, encoding: .utf8), "keep")
        XCTAssertEqual(try String(contentsOf: plan.entries[1].destination, encoding: .utf8), "other")
        XCTAssertTrue(manager.fileExists(atPath: a.path))
        XCTAssertTrue(manager.fileExists(atPath: b.path))
    }

    func testRejectNestedSourcesAndDescendantViaSymlink() throws {
        let parent = try FinderFileOperations.createNewFolder(in: root, folderName: "父目录")
        let child = try FinderFileOperations.createNewFolder(in: parent, folderName: "子目录")
        let alias = root.appendingPathComponent("别名")
        try manager.createSymbolicLink(at: alias, withDestinationURL: child)
        for operation in [FileTransfer.Operation.copy, .move] {
            XCTAssertThrowsError(try FileTransfer.preview(sources: [parent], to: alias, operation: operation))
            XCTAssertThrowsError(try FileTransfer.preview(sources: [parent], to: parent, operation: operation))
            XCTAssertThrowsError(try FileTransfer.preview(sources: [child, parent], to: target, operation: operation))
        }
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: child.path).isEmpty)
    }

    func testMoveWithinParentRejectedAndCopyNumbered() throws {
        let hidden = try file(".env")
        XCTAssertThrowsError(try FileTransfer.preview(sources: [hidden], to: root, operation: .move))
        let copy = try FileTransfer.preview(sources: [hidden], to: root, operation: .copy)
        XCTAssertEqual(copy.entries.first?.destination.lastPathComponent, ".env 2")
        XCTAssertThrowsError(try FileTransfer.preview(sources: [], to: root, operation: .copy))
        XCTAssertThrowsError(try FileTransfer.preview(sources: [hidden], to: hidden, operation: .copy))
    }

    func testMoveDirectoryAndUndoAfterRestoringConflict() throws {
        let folder = try FinderFileOperations.createNewFolder(in: root, folderName: "设计.原件")
        _ = try file("nested", in: folder)
        _ = try file("设计.原件", in: target)
        let data = try file("file")
        let plan = try FileTransfer.preview(sources: [folder, data], to: target, operation: .move)
        XCTAssertEqual(plan.entries.first?.destination.lastPathComponent, "设计.原件 2")
        let undo = try XCTUnwrap(FileTransfer.execute(plan).undo)
        let replacement = try file("file", text: "new")
        let partial = FileTransfer.execute(undo)
        XCTAssertEqual(partial.completed.count, 1)
        XCTAssertEqual(partial.failures.map(\.entry.destination), [data])
        XCTAssertEqual(try String(contentsOf: replacement, encoding: .utf8), "new")
        XCTAssertTrue(manager.fileExists(atPath: folder.appendingPathComponent("nested").path))
        try manager.removeItem(at: replacement)
        let retry = try XCTUnwrap(partial.retry)
        XCTAssertEqual(FileTransfer.execute(retry).completed.count, 1)
        XCTAssertEqual(try String(contentsOf: data, encoding: .utf8), "original")
    }

    func testLateCollisionNeverOverwrittenAndOnlySuccessCanUndo() throws {
        let a = try file("a")
        let b = try file("b")
        let move = try FileTransfer.preview(sources: [a, b], to: target, operation: .move)
        let copy = try FileTransfer.preview(sources: [a], to: target, operation: .copy)
        let link = target.appendingPathComponent("a")
        try manager.createSymbolicLink(at: link, withDestinationURL: target.appendingPathComponent("missing"))
        XCTAssertEqual(FileTransfer.execute(copy).failures.count, 1)
        let report = FileTransfer.execute(move)
        XCTAssertEqual(report.failures.map(\.entry.source), [a])
        let undo = try XCTUnwrap(report.undo)
        XCTAssertEqual(undo.entries.map(\.destination), [b])
        XCTAssertTrue(FileTransfer.execute(undo).failures.isEmpty)
        XCTAssertTrue(manager.fileExists(atPath: a.path))
        XCTAssertTrue(manager.fileExists(atPath: b.path))
        XCTAssertNoThrow(try manager.destinationOfSymbolicLink(atPath: link.path))
    }

    func testSourceReplacementBeforeExecuteOrUndoIsRejected() throws {
        let item = try file("a")
        let move = try FileTransfer.preview(sources: [item], to: target, operation: .move)
        let undo = try XCTUnwrap(FileTransfer.execute(move).undo)
        try manager.moveItem(at: undo.entries[0].source, to: root.appendingPathComponent("different"))
        let replacement = try file("a", in: target, text: "new")
        XCTAssertEqual(FileTransfer.execute(undo).failures.count, 1)
        XCTAssertFalse(manager.fileExists(atPath: item.path))
        XCTAssertEqual(try String(contentsOf: replacement, encoding: .utf8), "new")
    }

    func testDestinationReplacementAfterPreviewDoesNotRedirectWrites() throws {
        let item = try file("test.txt")
        let plan = try FileTransfer.preview(sources: [item], to: target, operation: .move)
        let other = try FinderFileOperations.createNewFolder(in: root, folderName: "其他位置")
        try manager.moveItem(at: target, to: root.appendingPathComponent("old"))
        try manager.createSymbolicLink(at: target, withDestinationURL: other)
        XCTAssertEqual(FileTransfer.execute(plan).failures.count, 1)
        XCTAssertTrue(manager.fileExists(atPath: item.path))
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: other.path).isEmpty)
    }

    func testMoveLinkWithoutModifyingItsTarget() throws {
        let file = try file("reference.txt")
        let link = root.appendingPathComponent("shortcut")
        try manager.createSymbolicLink(at: link, withDestinationURL: file)
        let plan = try FileTransfer.preview(sources: [link], to: target, operation: .move)
        let report = FileTransfer.execute(plan)
        let moved = try XCTUnwrap(report.completed.first?.destination)
        XCTAssertNoThrow(try manager.destinationOfSymbolicLink(atPath: moved.path))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "original")
        XCTAssertTrue(FileTransfer.execute(try XCTUnwrap(report.undo)).failures.isEmpty)
        XCTAssertNoThrow(try manager.destinationOfSymbolicLink(atPath: link.path))
    }
}
