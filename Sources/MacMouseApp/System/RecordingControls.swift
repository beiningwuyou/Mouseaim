import AppKit
import QuartzCore
import SwiftUI

@MainActor
final class RecordingControls: ObservableObject {
    enum Phase { case preparing, running, pausing, paused, moving, saving }

    @Published private(set) var phase = Phase.preparing
    @Published var lowSpace = false
    var stoppedForSpace = false
    private var started: TimeInterval?
    private var captured: TimeInterval = 0
    var togglePause: (() -> Void)?
    var stop: (() -> Void)?
    var discard: (() -> Void)?
    var showsMove = true
    var beginMove: (() -> Bool)?
    var moveBy: ((CGSize) -> Void)?
    var endMove: ((_ cancelled: Bool) -> Void)?
    var onChange: (() -> Void)?

    var canToggle: Bool { phase == .running || phase == .paused }

    func set(_ newPhase: Phase, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let started { captured += max(0, now - started) }
        if newPhase == .preparing { captured = 0; lowSpace = false; stoppedForSpace = false }
        started = newPhase == .running ? now : nil
        phase = newPhase
        onChange?()
    }

    func time(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String {
        let seconds = Int(captured + max(0, now - (started ?? now)))
        if seconds < 3600 { return String(format: "%02d:%02d", seconds / 60, seconds % 60) }
        return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

struct RecordingBar: View {
    static let size = CGSize(width: 268, height: 54)
    @ObservedObject var controls: RecordingControls
    @State private var confirming = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 7) {
            if controls.phase != .saving && !confirming {
                Button("删除本次录屏", systemImage: "trash") { confirming = true }
                    .buttonStyle(PaletteButtonStyle())
                    .foregroundStyle(.secondary)
                    .help("删除本次录屏…")
                Divider().frame(height: 17)
            }
            HStack(spacing: 7) {
                if controls.lowSpace {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .accessibilityLabel("存档空间不足")
                        .help("存档空间不足，空间过低时将自动停止并尝试保存。")
                } else {
                    Circle().fill(controls.phase == .running ? Color.red : .orange)
                        .frame(width: 8, height: 8)
                }
                if controls.phase == .running {
                    TimelineView(.periodic(from: .now, by: 0.25)) { timeline in
                        if controls.lowSpace && Int(timeline.date.timeIntervalSinceReferenceDate) % 4 < 2 {
                            Text("空间不足").foregroundStyle(.orange).font(.callout)
                        } else {
                            elapsedTime
                        }
                    }
                } else {
                    elapsedTime
                }
            }
            Divider().frame(height: 17)
            if controls.phase == .saving {
                ProgressView().controlSize(.small).accessibilityLabel("正在结束录制")
            } else if confirming {
                Button("取消", systemImage: "xmark") { confirming = false }
                    .buttonStyle(PaletteButtonStyle()).help("取消")
                Button("确认删除本次录屏", systemImage: "trash.fill", role: .destructive) { controls.discard?() }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.circle).tint(.red)
                    .help("确认删除本次录屏")
            } else {
                if controls.showsMove {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28, height: 28)
                        .background(Color.accentColor.opacity(controls.phase == .moving ? 0.18 : 0.08), in: Circle())
                        .opacity(controls.canToggle || controls.phase == .moving ? 1 : 0.4)
                        .overlay { RecordingMoveHandle(controls: controls) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("移动录屏区域")
                        .help("拖动录屏区域")
                }
                let paused = controls.phase == .paused
                Button(paused ? "继续" : "暂停", systemImage: paused ? "play.fill" : "pause.fill") {
                    controls.togglePause?()
                }
                .buttonStyle(PaletteButtonStyle())
                .disabled(!controls.canToggle)
                .help(paused ? "继续录制" : "暂停录制")
                Button("停止", systemImage: "stop.fill") { controls.stop?() }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.circle).tint(.red)
                    .accessibilityLabel("停止并保存")
                    .help("停止并保存录屏")
            }
        }
        .labelStyle(.iconOnly)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: controls.phase)
        .padding(.horizontal, 11).frame(height: 40)
        .environment(\.controlActiveState, .active)
        .controlSurface(in: Capsule())
        .padding(5)
        .frame(width: Self.size.width, height: Self.size.height)
        .fixedSize()
    }

    private var elapsedTime: some View {
        let text = controls.time()
        return Text(text).monospacedDigit().font(.body.weight(.semibold))
            .frame(minWidth: 45, alignment: .leading)
            .accessibilityLabel("录制时长 \(text)")
    }
}

/// A non-activating panel can move under the pointer. Track absolute screen
/// positions rather than accumulating deltas in the panel's coordinate space.
struct RecordingMoveHandle: NSViewRepresentable {
    let controls: RecordingControls

    func makeNSView(context: Context) -> Handle { Handle(controls: controls) }
    func updateNSView(_ view: Handle, context: Context) {}
    static func dismantleNSView(_ view: Handle, coordinator: ()) { view.finish(cancelled: true) }

    final class Handle: NSView {
        private weak var controls: RecordingControls?
        private var origin: CGPoint?
        private var lastDelta: CGSize?
        private var dragging = false

        init(controls: RecordingControls) {
            self.controls = controls
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            guard controls?.canToggle == true else { return }
            origin = window?.convertPoint(toScreen: event.locationInWindow)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin, let point = window?.convertPoint(toScreen: event.locationInWindow) else { return }
            let delta = CGSize(width: point.x - origin.x, height: point.y - origin.y)
            if !dragging {
                // A click or a tiny tremor must not create another video part.
                guard hypot(delta.width, delta.height) >= 2 else { return }
                guard controls?.beginMove?() == true else { self.origin = nil; return }
                dragging = true
                NSCursor.closedHand.set()
            }
            guard lastDelta != delta else { return }
            lastDelta = delta
            controls?.moveBy?(delta)
        }

        override func rightMouseDown(with event: NSEvent) { finish(cancelled: true) }

        override func mouseUp(with event: NSEvent) {
            if dragging { mouseDragged(with: event) }
            finish(cancelled: false)
        }

        func finish(cancelled: Bool) {
            origin = nil
            lastDelta = nil
            guard dragging else { return }
            dragging = false
            NSCursor.arrow.set()
            controls?.endMove?(cancelled)
        }
    }
}

/// This panel is click-through everywhere, including outside the selection.
final class RecordingMask: NSView {
    private let surface = CALayer()
    private let top = CALayer(), bottom = CALayer(), left = CALayer(), right = CALayer()
    private let outline = CALayer()

    var area: CGRect {
        didSet { if area != oldValue { moveLayers() } }
    }

    init(size: CGSize, area: CGRect) {
        self.area = area
        super.init(frame: CGRect(origin: .zero, size: size))
        surface.frame = bounds
        surface.masksToBounds = true
        let dim = NSColor.black.withAlphaComponent(0.34).cgColor
        for shade in [top, bottom, left, right] {
            shade.backgroundColor = dim
            surface.addSublayer(shade)
        }
        outline.borderColor = NSColor.white.withAlphaComponent(0.82).cgColor
        outline.borderWidth = 1
        surface.addSublayer(outline)
        moveLayers()
    }

    required init?(coder: NSCoder) { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        guard newWindow != nil, layer !== surface else { return }
        // Install the hosted layer before enabling layer backing. The compositor
        // can then move solid rectangles without repainting a display-sized image.
        layer = surface
        wantsLayer = true
    }

    private func moveLayers() {
        // Keep all four strips disjoint and the entire one-point border outside
        // the crop. Some displays omit this click-through panel from exclusion.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bottom.frame = CGRect(x: 0, y: 0, width: bounds.width, height: area.minY)
        top.frame = CGRect(x: 0, y: area.maxY, width: bounds.width, height: bounds.height - area.maxY)
        left.frame = CGRect(x: 0, y: area.minY, width: area.minX, height: area.height)
        right.frame = CGRect(x: area.maxX, y: area.minY, width: bounds.width - area.maxX, height: area.height)
        outline.frame = area.insetBy(dx: -outline.borderWidth, dy: -outline.borderWidth)
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        // Standalone bitmap snapshots use the same geometry as the live panel.
        guard layer !== surface, let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        surface.render(in: context)
    }
}

private final class RecordingBarHost: NSHostingView<RecordingBar> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class RecordingOverlay {
    private var windows: [NSPanel] = []
    private weak var bar: NSPanel?
    private weak var mask: RecordingMask?
    private var selection: CGRect = .zero
    private var visible: CGRect = .zero
    private var dragStart: CGRect = .zero
    private var barStart: CGRect = .zero

    func containsBar(_ point: CGPoint) -> Bool {
        guard let bar, bar.isVisible else { return false }
        return bar.frame.contains(point)
    }

    var ids: Set<CGWindowID> {
        Set(windows.compactMap { CGWindowID(exactly: $0.windowNumber) })
    }

    /// All coordinates here are AppKit global points, y up.
    static func position(area: CGRect, size: CGSize, visible: CGRect) -> CGRect {
        let x = min(max((area.midX - size.width / 2).rounded(), visible.minX), visible.maxX - size.width)
        let above = area.maxY + 3, below = area.minY - size.height - 3
        let top = visible.maxY - size.height
        let y = above <= top ? above : (below >= visible.minY ? below : top)
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    func show(area: CGRect, screen: NSScreen, controls: RecordingControls) {
        dismiss()
        selection = area
        visible = screen.visibleFrame.insetBy(dx: 5, dy: 5)
        let local = area.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        if !area.contains(screen.frame) {
            let view = RecordingMask(size: screen.frame.size, area: local)
            mask = view
            let window = panel(screen.frame, content: view)
            window.ignoresMouseEvents = true
            window.orderFrontRegardless()
        }
        let host = RecordingBarHost(rootView: RecordingBar(controls: controls))
        let frame = Self.position(area: area, size: host.fittingSize, visible: visible)
        let bar = panel(frame, content: host)
        self.bar = bar
        bar.isMovableByWindowBackground = true
        bar.hasShadow = true
        bar.orderFrontRegardless()
    }

    func beginMove() {
        dragStart = selection
        barStart = bar?.frame ?? .zero
    }

    func preview(_ move: RecordingMove) {
        let dx = move.target.minX - move.origin.minX
        let dy = move.origin.minY - move.target.minY
        let target = dragStart.offsetBy(dx: dx, dy: dy)
        guard move.released || target != selection,
              let mask, let frame = mask.window?.frame, let bar else { return }
        selection = target
        mask.area = selection.offsetBy(dx: -frame.minX, dy: -frame.minY)
        var next = barStart.offsetBy(dx: dx, dy: dy)
        if move.released && move.target == move.origin {
            next = barStart
        } else {
            next.origin.x = min(max(visible.minX, next.minX), visible.maxX - next.width)
            next.origin.y = min(max(visible.minY, next.minY), visible.maxY - next.height)
            // At an edge the handle can overlap the crop. Snap back outside
            // on release, without jumping away from the pointer mid-drag.
            if move.released && next.intersects(selection) {
                next = Self.position(area: selection, size: next.size, visible: visible)
            }
        }
        if next.origin != bar.frame.origin { bar.setFrameOrigin(next.origin) }
        guard move.released else { return }
        if !bar.isMovableByWindowBackground && selection.intersects(bar.frame) {
            bar.orderOut(nil)
        }
        // Submit the final hole (including a cancelled drag) before capture resumes.
        CATransaction.flush()
    }

    /// A click-through mask may not be enumerated by the compositor. It
    /// draws strictly outside the captured pixels and can remain on screen.
    func verifyExclusion(_ excluded: Set<CGWindowID>) {
        guard let bar, let id = CGWindowID(exactly: bar.windowNumber), !excluded.contains(id) else { return }
        // Some display configurations omit auxiliary panels. Keep controls
        // outside the pixels in that case, or use the settings/menu fallback.
        bar.hasShadow = false
        bar.isMovableByWindowBackground = false
        if selection.intersects(bar.frame) { bar.orderOut(nil) }
    }

    func dismiss() {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        mask = nil
        bar = nil
    }

    private func panel(_ rect: CGRect, content: NSView) -> NSPanel {
        let panel = NSPanel(contentRect: rect, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.contentView = content
        panel.setFrame(rect, display: false)
        windows.append(panel)
        return panel
    }
}
