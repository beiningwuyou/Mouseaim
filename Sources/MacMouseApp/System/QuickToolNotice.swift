import AppKit
import SwiftUI

/// Non-activating feedback for tools launched while the settings window is hidden.
@MainActor
final class QuickToolNotice {
    private var panel: NSPanel?
    private var timer: Task<Void, Never>?

    static func bubble(_ message: String, nearPointer: Bool) -> some View {
        Text(verbatim: message)
            .font(nearPointer ? .callout.weight(.medium) : .body.weight(.medium))
            .multilineTextAlignment(.center)
            .lineLimit(nearPointer ? 2 : nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 340)
            .padding(.horizontal, nearPointer ? 13 : 17).padding(.vertical, nearPointer ? 8 : 12)
            .macMouseMaterial().padding(6)
    }

    func show(_ message: String, nearPointer: Bool = false) {
        hide()
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let content = NSHostingView(rootView: Self.bubble(message, nearPointer: nearPointer))
        let size = content.fittingSize
        let frame = screen.visibleFrame
        let rect: CGRect
        if nearPointer {
            let bounds = frame.insetBy(dx: 6, dy: 6)
            let x = min(max(point.x - size.width / 2, bounds.minX), bounds.maxX - size.width)
            let y = point.y - size.height - 20
            let origin = y < bounds.minY ? min(bounds.maxY - size.height, point.y + 22) : y
            rect = CGRect(origin: CGPoint(x: x, y: origin), size: size).integral
        } else {
            rect = NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 15,
                          width: size.width, height: size.height)
        }
        let panel = NSPanel(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.contentView = content
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        self.panel = panel
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.hide()
        }
    }

    func hide() {
        timer?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }
}
