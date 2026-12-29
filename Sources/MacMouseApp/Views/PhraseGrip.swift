import AppKit
import SwiftUI

/// Local mouse tracking leaves both the drag pasteboard and the user's clipboard alone.
struct PhraseGrip: NSViewRepresentable {
    let id: UUID
    let height: CGFloat
    let generation: UUID
    let onDrag: (Int?) -> Void
    let onEnd: (Int?) -> Void

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ handle: Handle, context: Context) {
        handle.identifier = NSUserInterfaceItemIdentifier("MacMouse.PhraseGrip.\(id.uuidString)")
        if handle.grip?.generation != generation { handle.stopTracking() }
        handle.grip = self
    }

    final class Handle: NSView {
        fileprivate var grip: PhraseGrip?
        private var start: NSPoint?
        private var tracking = false
        private var location = NSPoint.zero
        private var scrolling: Task<Void, Never>?

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            location = event.locationInWindow
            if !tracking {
                guard hypot(location.x - start.x, location.y - start.y) >= 4 else { return }
                tracking = true
                scrolling = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                        guard let self, self.tracking else { return }
                        self.scrollIfNeeded()
                    }
                }
            }
            grip?.onDrag(rowOffset)
        }

        override func mouseUp(with event: NSEvent) {
            location = event.locationInWindow
            let deliver = tracking
            stopTracking()
            if deliver { grip?.onEnd(rowOffset) }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stopTracking() }
            super.viewWillMove(toWindow: newWindow)
        }

        fileprivate func stopTracking() {
            scrolling?.cancel()
            scrolling = nil
            start = nil
            tracking = false
        }

        private var rowOffset: Int? {
            guard let grip, let clip = enclosingScrollView?.contentView,
                  clip.bounds.contains(clip.convert(location, from: nil)) else { return nil }
            // Aim anywhere in the adjacent row to move one slot.
            return Int(((convert(location, from: nil).y - bounds.midY) / grip.height).rounded())
        }

        private func scrollIfNeeded() {
            guard let scroll = enclosingScrollView, rowOffset != nil else { return }
            let clip = scroll.contentView
            let y = clip.convert(location, from: nil).y
            let amount: CGFloat = y < clip.bounds.minY + 22 ? -12 : (y > clip.bounds.maxY - 22 ? 12 : 0)
            guard amount != 0 else { return }
            let next = clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: amount))
            guard next.origin != clip.bounds.origin else { return }
            clip.scroll(to: next.origin)
            scroll.reflectScrolledClipView(clip)
            grip?.onDrag(rowOffset)
        }
    }
}
