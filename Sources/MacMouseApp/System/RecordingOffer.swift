import AppKit
import SwiftUI

/// A completed screenshot must leave the original application ready to paste.
@MainActor
final class RecordingOffer {
    private var panel: OfferPanel?
    private var timeout: Task<Void, Never>?
    private var localClick: Any?
    private var outsideClick: Any?

    var isPresented: Bool { panel?.isVisible == true }

    func contains(_ point: CGPoint) -> Bool {
        guard let panel, panel.isVisible, let primary = NSScreen.screens.first else { return false }
        return panel.frame.contains(CGPoint(x: point.x, y: primary.frame.maxY - point.y))
    }

    @discardableResult
    func show(area: CGRect, endPoint: CGPoint, status: String = "已复制",
              open: (() -> Void)? = nil, gif: (() -> Void)? = nil, copy: (() -> Void)? = nil,
              record: (() -> Void)? = nil, add: (() -> Void)? = nil, pin: (() -> Void)? = nil,
              batch: ScreenshotBatchAction? = nil) -> Bool {
        dismiss()
        guard record != nil || add != nil || pin != nil || open != nil, let primary = NSScreen.screens.first else { return false }
        let rect = CGRect(x: area.minX, y: primary.frame.maxY - area.maxY, width: area.width, height: area.height)
        let end = CGPoint(x: endPoint.x, y: primary.frame.maxY - endPoint.y)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(rect) })
                ?? NSScreen.screens.first(where: { $0.frame.contains(end) }) ?? NSScreen.main else { return false }
        let window = OfferPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        func dismissThen(_ action: (() -> Void)?) -> (() -> Void)? {
            guard let action else { return nil }
            return { [weak self, weak window] in
                guard let self, let window, self.panel === window else { return }
                self.dismiss()
                action()
            }
        }
        let view = OfferHostingView(rootView: OfferContent(
            status: status, record: dismissThen(record), add: dismissThen(add), pin: dismissThen(pin),
            open: dismissThen(open), gif: dismissThen(gif), copy: dismissThen(copy),
            batchCount: batch?.count ?? 0, addBatch: dismissThen(batch?.add),
            close: { [weak self, weak window] in
                guard let window, self?.panel === window else { return }
                self?.dismiss()
            },
            exited: { [weak self, weak window] in
                guard let window, self?.panel === window else { return }
                self?.scheduleDismissal()
            }
        ))
        let measured = view.fittingSize
        let size = CGSize(width: ceil(measured.width), height: ceil(measured.height))
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        guard size.width <= visible.width, size.height <= visible.height else { return false }
        let frame = Self.position(area: rect, size: size, visible: visible,
                                  avoiding: [end, NSEvent.mouseLocation])
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hidesOnDeactivate = false
        window.hasShadow = true
        window.animationBehavior = .none
        window.level = .statusBar
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        window.contentView = view
        window.setFrame(frame, display: true)
        panel = window
        window.presentPalette()
        scheduleDismissal()

        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClick = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak window] event in
            if let window, self?.panel === window, event.window !== window { self?.dismiss() }
            return event
        }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self, weak window] _ in
            guard let window, self?.panel === window else { return }
            self?.dismiss()
        }
        return true
    }

    func dismiss() {
        timeout?.cancel()
        timeout = nil
        if let localClick { NSEvent.removeMonitor(localClick) }
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        localClick = nil
        outsideClick = nil
        let window = panel
        panel = nil
        window?.orderOut(nil)
    }

    isolated deinit { dismiss() }

    private func scheduleDismissal() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            // Inactive panels may not get hover callbacks until the mouse moves.
            while let panel = self?.panel, panel.frame.contains(NSEvent.mouseLocation) {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
            self?.dismiss()
        }
    }

    /// AppKit coordinates. Prefer free space outside the selection, then use
    /// an inside edge for near-full-screen captures without covering the pointer.
    static func position(area: CGRect, size: CGSize, visible: CGRect, avoiding points: [CGPoint]) -> CGRect {
        let x = min(max((area.midX - size.width / 2).rounded(), visible.minX), visible.maxX - size.width)
        let rows = [area.minY - 6 - size.height, area.maxY + 6,
                    visible.minY, visible.maxY - size.height, visible.midY - size.height / 2]
        let frames = rows.map { CGRect(origin: CGPoint(x: x, y: $0), size: size) }
        return frames.first { frame in
            visible.contains(frame) && !points.contains(where: { frame.insetBy(dx: -16, dy: -16).contains($0) })
        } ?? frames[2]
    }
}

private final class OfferPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class OfferHostingView: NSHostingView<OfferContent> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct OfferContent: View {
    let status: String
    let record: (() -> Void)?
    let add: (() -> Void)?
    var pin: (() -> Void)? = nil
    var open: (() -> Void)? = nil
    var gif: (() -> Void)? = nil
    var copy: (() -> Void)? = nil
    var batchCount = 0
    var addBatch: (() -> Void)? = nil
    let close: () -> Void
    let exited: () -> Void

    var body: some View {
        let warning = status.contains("未复制")
        HStack(spacing: 8) {
            Label {
                Text(status).foregroundStyle(.secondary)
            } icon: {
                Image(systemName: warning ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(warning ? Color.orange : Color.green)
            }
            .fixedSize()
            Divider().frame(height: 17).padding(.horizontal, 3)
            if let pin {
                Button("贴图", systemImage: "pin", action: pin)
                    .buttonStyle(PaletteButtonStyle())
                    .help("贴到桌面，点图片可编辑")
            }
            if let add {
                if batchCount > 1, let addBatch {
                    if pin != nil { Divider().frame(height: 17).padding(.horizontal, 3) }
                    Label("加入中转站", systemImage: "basket").fixedSize()
                    Button("仅这张", action: add)
                        .buttonStyle(.bordered)
                        .accessibilityLabel("仅将这张截图加入中转站")
                    Button("全部 \(batchCount) 张", action: addBatch)
                        .buttonStyle(.borderedProminent)
                        .accessibilityLabel("将全部 \(batchCount) 张截图加入中转站")
                        .help("按截图顺序加入最近 \(batchCount) 张，保留存档")
                } else {
                    Button("加入中转站", systemImage: "basket", action: add)
                        .buttonStyle(.bordered)
                        .help(open == nil ? "将这张截图加入中转站，保留存档" : "将录屏文件加入中转站，保留原文件")
                }
            }
            if let record {
                Button(action: record) {
                    Label {
                        Text("录制选区")
                    } icon: {
                        Image(systemName: "record.circle").foregroundStyle(.red)
                    }
                    .fixedSize()
                }.buttonStyle(.bordered)
            }
            if let copy {
                Button("复制视频", action: copy).buttonStyle(.bordered)
                    .help("将视频文件复制到剪贴板")
            }
            if let gif {
                Button("转为 GIF", action: gif).buttonStyle(.bordered)
                    .help("将整段录屏另存为循环播放的 GIF")
            }
            if let open {
                Button("打开", systemImage: "play.fill", action: open)
                    .buttonStyle(.borderedProminent).help("使用系统默认播放器打开录屏")
            }
            Button("关闭", systemImage: "xmark.circle.fill", action: close)
                .labelStyle(.iconOnly)
                .foregroundStyle(.secondary)
                .buttonStyle(PaletteButtonStyle())
                .help("关闭")
        }
        .padding(.leading, 15).padding(.trailing, 7).padding(.vertical, 6)
        .environment(\.controlActiveState, .active)
        .controlSurface(in: Capsule())
        .padding(4)
        .fixedSize()
        .onHover { if !$0 { exited() } }
    }
}
