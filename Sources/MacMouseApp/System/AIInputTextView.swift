import AppKit

/// Finder also offers a plain path representation. Never insert that fallback
/// when the user pasted or dropped a file, even if importing the file fails.
@MainActor
final class AIInputTextView: NSTextView {
    weak var session: AISession?

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + super.readablePasteboardTypes
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + super.acceptableDragTypes
    }

    private func importFiles(from board: NSPasteboard) -> Bool {
        guard isEditable, let session else { return false }
        session.importFiles(from: board)
        return true
    }

    override func readSelection(from board: NSPasteboard) -> Bool {
        guard board.types?.contains(.fileURL) == true else { return super.readSelection(from: board) }
        return importFiles(from: board)
    }

    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard board.types?.contains(.fileURL) == true else { return super.readSelection(from: board, type: type) }
        return importFiles(from: board)
    }

    override func dragOperation(for sender: NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        guard sender.draggingPasteboard.types?.contains(.fileURL) == true else {
            return super.dragOperation(for: sender, type: type)
        }
        return isEditable && session != nil && sender.draggingSourceOperationMask.contains(.copy) ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        guard board.types?.contains(.fileURL) == true else { return super.performDragOperation(sender) }
        return sender.draggingSourceOperationMask.contains(.copy) && importFiles(from: board)
    }
}
