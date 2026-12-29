import AppKit
import SwiftUI

enum PinEditorAction {
    case choose(PinEditorTool)
    case undo, redo, select, share, copy, done, close, keepEditing, discard
}

struct PinEditorBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var tool: PinEditorTool?
    var canUndo: Bool
    var canRedo: Bool
    var compact = false
    var isDraft = false
    var isSaving = false
    var confirmingDiscard = false
    var action: (PinEditorAction) -> Void
    var move: (CGPoint) -> Void

    var body: some View {
        HStack(spacing: compact ? 2 : 3) {
            if isSaving {
                ProgressView().controlSize(.small)
                Text("正在存档…").padding(.leading, 4).frame(minHeight: 28)
            } else if confirmingDiscard {
                HStack(spacing: 12) {
                    Label("丢弃未存档的截图？", systemImage: "lock")
                    Button("继续编辑") { action(.keepEditing) }
                    Button("丢弃", role: .destructive) { action(.discard) }
                }
                .padding(.leading, 5)
                .frame(minHeight: 28)
            } else {
                controls
            }
        }
        .environment(\.controlActiveState, .active)
        .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, 6)
        .macMouseMaterial()
        .padding(4)
        .fixedSize()
    }

    @ViewBuilder private var controls: some View {
        control(.close, isDraft ? "丢弃截图…" : "关闭贴图", "xmark.circle.fill")
            .foregroundStyle(.secondary)
        if isDraft {
            Label("未存档", systemImage: "lock.fill")
                .foregroundStyle(.secondary)
                .font(.callout)
                .padding(.trailing, 5)
        }
        if !compact {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .frame(width: 24, height: 28)
                .overlay { PinMoveHandle(move: move) }
                .help("拖动贴图")
        }
        ForEach([PinEditorTool.crop, .mask, .mosaic], id: \.self) { item in
            let selected = tool == item
            let showText = !compact
            Button { action(.choose(item)) } label: {
                HStack(spacing: 5) {
                    Image(systemName: item.symbol)
                        .frame(width: 16)
                    if showText { Text(item.title).fixedSize() }
                }
                .padding(.horizontal, 6)
                .frame(height: 28)
                .contentShape(Rectangle())
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .background(Color.accentColor.opacity(selected ? 0.12 : 0), in: Capsule())
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
            }
            .buttonStyle(PaletteButtonStyle())
            .accessibilityLabel(item.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(item == .mask ? "不透明遮挡，适合隐藏敏感内容" : item.title)
        }
        annotations
        Divider().frame(height: 16)
        control(.undo, "撤销", "arrow.uturn.backward").disabled(!canUndo)
        control(.redo, "重做", "arrow.uturn.forward").disabled(!canRedo)
        Divider().frame(height: 16)
        control(.select, "多选", "checkmark.circle", showText: !compact)
        if isDraft {
            control(.share, "复制并存档后可分享", "square.and.arrow.up")
                .disabled(true)
            control(.copy, "复制并存档，继续编辑", "doc.on.doc")
            Button("复制并存档") { action(.done) }
                .buttonStyle(.borderedProminent)
                .help("复制并存档，结束编辑并保留贴图")
        } else {
            control(.share, "分享", "square.and.arrow.up")
            if compact {
                control(.copy, "复制", "doc.on.doc")
            } else {
                Button("复制", systemImage: "doc.on.doc") { action(.copy) }
                    .buttonStyle(.bordered)
            }
            Button("完成") { action(.done) }
                .buttonStyle(.borderedProminent)
                .help("完成编辑并保留贴图")
        }
    }

    private var annotations: some View {
        let chosen = tool.flatMap { PinEditorTool.annotations.contains($0) ? $0 : nil }
        return Menu {
            ForEach(PinEditorTool.annotations, id: \.self) { item in
                Button(item.title, systemImage: item == chosen ? "checkmark" : item.symbol) {
                    action(.choose(item))
                }
            }
            if let chosen {
                Divider()
                Button("结束标注") { action(.choose(chosen)) }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: chosen?.symbol ?? "pencil.tip.crop.circle").frame(width: 16)
                if !compact { Text(chosen?.title ?? "标注").fixedSize() }
            }
            .foregroundStyle(chosen != nil ? Color.accentColor : Color.primary)
            .padding(.horizontal, 6).frame(height: 28)

        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .background(Color.accentColor.opacity(chosen != nil ? 0.15 : 0), in: Capsule())
        .help("箭头、矩形、画笔和文字")
    }

    private func control(_ command: PinEditorAction, _ name: String, _ symbol: String,
                         showText: Bool = false) -> some View {
        Button { action(command) } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol).frame(width: 16)
                if showText { Text(name) }
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(PaletteButtonStyle())
        .fixedSize()
        .accessibilityLabel(name)
        .help(name)
    }
}

private struct PinMoveHandle: NSViewRepresentable {
    let move: (CGPoint) -> Void

    func makeNSView(context: Context) -> Handle {
        let view = Handle()
        view.move = move
        return view
    }

    func updateNSView(_ view: Handle, context: Context) { view.move = move }

    final class Handle: NSView {
        var move: ((CGPoint) -> Void)?
        private var lastPoint: CGPoint?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            lastPoint = window?.convertPoint(toScreen: event.locationInWindow)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let lastPoint, let point = window?.convertPoint(toScreen: event.locationInWindow) else { return }
            move?(CGPoint(x: point.x - lastPoint.x, y: point.y - lastPoint.y))
            self.lastPoint = point
        }

        override func mouseUp(with event: NSEvent) { lastPoint = nil }
    }
}

/// The same material and controls as the floating editor. Used by the app's
/// offscreen preview pass, without opening a pin or requesting screen access.
struct PinEditorPreview: View {
    let image: CGImage
    var body: some View {
        VStack(spacing: 4) {
            PinEditorBar(tool: .mask, canUndo: true, canRedo: false, action: { _ in }, move: { _ in })
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: .black.opacity(0.17), radius: 8, y: 3)
        }
        .padding(18)
    }
}
