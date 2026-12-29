import AppKit
import MacMouseCore
import SwiftUI

private final class NonActivatingRadialPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class RadialPanelOverlayState: ObservableObject {
    @Published public var context: PanelContext = .finder
    @Published public var layout = MacMouseConfiguration.default.panelLayout(for: .finder)
    @Published public var customActions: [String: CustomAction] = [:]
    @Published public var highlightedSlot: Int? = nil
    @Published var recording = false
}

/// The center is in global CG coordinates. In toolbar-only mode it's the
/// neutral pointer position, 18 points above the first row of buttons.
@MainActor
public final class RadialPanelOverlayController {
    private var panel: NonActivatingRadialPanel?
    private let overlayState = RadialPanelOverlayState()
    var recording = false

    public init() {}

    /// Converts the NSScreen visibleFrame containing `cgPoint` into CG top-left coordinates
    /// so MouseGestureEngine and RadialPanelOverlayController share the exact same clamped center.
    public static func visibleCGBounds(for cgPoint: Point2D) -> Rect2D? {
        guard let primaryHeight = NSScreen.screens.first?.frame.height else { return nil }
        let appKitPoint = CGPoint(x: cgPoint.x, y: primaryHeight - cgPoint.y)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(appKitPoint) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return nil }
        // Convert AppKit bottom-left rect to CG top-left rect
        let cgTopY = primaryHeight - visible.maxY
        return Rect2D(
            x: Double(visible.minX),
            y: Double(cgTopY),
            width: Double(visible.width),
            height: Double(visible.height)
        )
    }

    public func show(
        centeredAt clampedCGCenter: Point2D,
        context: PanelContext,
        layout: PanelLayout,
        customActions: [String: CustomAction]
    ) {
        guard !layout.isEmpty else { dismiss(); return }
        overlayState.context = context
        overlayState.layout = layout
        overlayState.customActions = customActions
        overlayState.highlightedSlot = nil
        overlayState.recording = recording

        let panel = ensurePanel()

        let primaryHeight = NSScreen.screens.first?.frame.height ?? 900
        let appKitCenterY = primaryHeight - CGFloat(clampedCGCenter.y)
        let size = layout.panelSize
        let originX = CGFloat(clampedCGCenter.x) - size.width / 2
        let originY = appKitCenterY + layout.centerOffset - size.height
        // Symmetric shadow room keeps the content's origin and the engine's
        // pointer geometry identical even for a standalone toolbar.
        let frame = CGRect(origin: CGPoint(x: originX, y: originY), size: size)
        panel.setFrame(frame.insetBy(dx: -12, dy: -12), display: true)
        panel.presentPalette()
    }

    public func updateHighlight(_ slotIndex: Int?) {
        overlayState.highlightedSlot = slotIndex
    }

    public func dismiss() {
        overlayState.highlightedSlot = nil
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NonActivatingRadialPanel {
        if let existing = panel {
            return existing
        }
        let p = NonActivatingRadialPanel(
            contentRect: CGRect(origin: .zero, size: overlayState.layout.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .statusBar
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: FloatingRadialOverlayView(state: overlayState).padding(12))
        host.sizingOptions = []
        p.contentView = host
        self.panel = p
        return p
    }
}

struct FloatingRadialOverlayView: View {
    @ObservedObject var state: RadialPanelOverlayState

    var body: some View {
        VStack(spacing: PanelLayout.wheelToolGap) {
            if state.layout.hasWheel {
                RadialWheel(
                    slots: state.layout.slots,
                    customActions: state.customActions,
                    selected: state.highlightedSlot.flatMap { $0 < state.layout.slots.count ? $0 : nil },
                    interaction: .overlay, recording: state.recording,
                    focusedToolTitle: state.layout.toolbarTitle(at: state.highlightedSlot, actions: state.customActions,
                                                               recording: state.recording)
                )
            }
            if !state.layout.tools.isEmpty {
                PanelTools(ids: state.layout.tools, customActions: state.customActions,
                           selected: state.highlightedSlot, recording: state.recording, offsetIndex: state.layout.slots.count)
            }
        }
    }
}

extension PanelLayout {
    static var wheelToolGap: CGFloat {
        RadialWheelMath.utilityTop - RadialWheelMath.defaultPanelDiameter / 2
    }

    func toolbarTitle(at index: Int?, actions: [String: CustomAction], recording: Bool = false) -> String? {
        guard let index, index >= slots.count, tools.indices.contains(index - slots.count) else { return nil }
        let id = tools[index - slots.count]
        if recording && ["record", "fullRecord"].contains(id) { return "停止录屏" }
        return ActionCatalog.descriptor(for: id, customActions: actions).title
    }

    var panelSize: CGSize {
        let diameter = RadialWheelMath.defaultPanelDiameter
        let toolHeight = RadialWheelMath.utilityHeight
        let combined = diameter / 2 + RadialWheelMath.utilityTop + toolHeight
        let stripWidth = Double(tools.count) * RadialWheelMath.utilityWidth
        return hasWheel
            ? CGSize(width: max(diameter, stripWidth), height: tools.isEmpty ? diameter : combined)
            : CGSize(width: stripWidth, height: toolHeight)
    }

    var centerOffset: CGFloat {
        hasWheel ? RadialWheelMath.defaultPanelDiameter / 2 : -RadialWheelMath.standaloneUtilityTop
    }
}
