import AppKit
import MacMouseCore
import SwiftUI

enum GuideLesson: String, CaseIterable {
    case wheel = "快捷圆盘", desktop = "切换桌面", capture = "框选截图", collect = "收集文件"

    func hint(for device: GuideDevice, delay: Int) -> String {
        let pad = device == .pad
        switch self {
        case .wheel: return "在示例中按住\(pad ? "触控板" : "中键") \(delay) 毫秒，试试打开圆盘。"
        case .desktop: return "在示例中按住中键，直接向左或向右拖动。"
        case .capture: return "按住\(pad ? "触控板" : "右键")，十字出现后斜向拖动再松开。"
        case .collect: return "在示例中\(pad ? "用双指连按两次" : "双击右键")，把示例文件放进中转站。"
        }
    }

    func accepts(button: Int) -> Bool {
        button == 0 || button == (self == .wheel || self == .desktop ? 2 : 1)
    }

    func passes(delta: CGSize, armed: Bool, clicks: Int) -> Bool {
        switch self {
        case .wheel: armed
        case .desktop: abs(delta.width) >= 34 && abs(delta.width) > abs(delta.height)
        case .capture: armed && abs(delta.width) >= 10 && abs(delta.height) >= 10
        case .collect: clicks == 2
        }
    }
}

struct GuidePractice: View {
    @ObservedObject var appState: AppState
    let device: GuideDevice
    @Binding var completed: Set<GuideLesson>
    @State private var lesson: GuideLesson = .wheel
    @State private var start: CGPoint?
    @State private var cursor: CGPoint?
    @State private var armed = false
    @State private var result: Bool?
    @State private var arming: Task<Void, Never>?

    private var delay: Int {
        device == .pad ? appState.config.preferences.trackpadHoldDelayMs : appState.config.preferences.holdDelayMs
    }
    private var delta: CGSize {
        guard let start, let cursor else { return .zero }
        return CGSize(width: cursor.x - start.x, height: cursor.y - start.y)
    }

    var body: some View {
        VStack(spacing: 10) {
            Picker("练习手势", selection: $lesson) {
                ForEach(GuideLesson.allCases.filter { device != .pad || $0 != .desktop }, id: \.self) { item in
                    Text((completed.contains(item) ? "✓ " : "") + item.rawValue).tag(item)
                }
            }.pickerStyle(.segmented).labelsHidden()
            Text(lesson.hint(for: device, delay: delay)).font(.headline)
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.accentColor.opacity(0.075))
                illustration
                PracticeArea(tap: appState.eventTapController, down: begin, drag: move, up: finish)
            }
            .frame(height: 144)
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("练习区，\(lesson.hint(for: device, delay: delay))")
            if result == true {
                Label("已完成「\(lesson.rawValue)」，可切换到其他手势。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            } else {
                Text(result == false ? "再试一次，也可以用左键模拟。" : "可用左键或单指按下模拟。\(realGesture)")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .onChange(of: lesson) { reset() }
        .onDisappear { arming?.cancel() }
    }

    private var realGesture: String {
        switch lesson {
        case .wheel: device == .mouse ? "松开时执行所选动作。" : "实际使用时，三指按住打开圆盘。"
        case .desktop: "拖回起点可取消。"
        case .capture: device == .mouse ? "按住右键，拖到需要的范围后松开。" : "实际使用触控板时，请双指按住。"
        case .collect: "实际收集时需启用中转站和双击收集。"
        }
    }

    @ViewBuilder private var illustration: some View {
        switch lesson {
        case .wheel:
            if armed || result == true {
                ZStack {
                    Circle().fill(.background).frame(width: 130)
                    ForEach(0..<6) { i in
                        let radians = CGFloat(i) * .pi / 3
                        Image(systemName: ["camera", "clipboard", "globe", "sparkles", "viewfinder", "command"][i])
                            .foregroundStyle(.tint).offset(x: 47 * sin(radians), y: -47 * cos(radians))
                    }
                    Image(systemName: "cursorarrow").font(.title3)
                }
            } else {
                Image(systemName: "cursorarrow.click").font(.system(size: 44, weight: .light)).foregroundStyle(.tint)
            }
        case .desktop:
            HStack(spacing: 16) {
                ForEach(1...3, id: \.self) { index in
                    VStack {
                        Image(systemName: ["folder", "safari", "photo"][index-1]).font(.title2)
                        Text("桌面 \(index)").font(.caption)
                    }.frame(width: 150, height: 94)
                        .background(.background, in: .rect(cornerRadius: 8))
                }
            }.offset(x: max(-166, min(166, delta.width)))
        case .capture:
            Image(systemName: "photo").font(.system(size: 70, weight: .light)).foregroundStyle(.tint)
            if let start, let cursor, armed {
                Rectangle().fill(.blue.opacity(0.18)).border(.blue, width: 2)
                    .frame(width: abs(delta.width), height: abs(delta.height))
                    .position(x: (cursor.x + start.x)/2, y: (cursor.y + start.y)/2)
                Image(systemName: "plus").foregroundStyle(.tint).position(cursor)
            }
        case .collect:
            VStack(spacing: 10) {
                Image(systemName: result == true ? "tray.full.fill" : "doc.richtext.fill")
                    .font(.system(size: 44)).foregroundStyle(.tint)
                Text(result == true ? "中转站 · 1 个文件" : "设计说明.pdf").font(.callout)
            }
        }
    }

    private func reset() {
        arming?.cancel()
        start = nil
        cursor = nil
        result = nil
        armed = false
    }

    private func begin(_ point: CGPoint, button: Int) {
        reset()
        guard lesson.accepts(button: button) else { result = false; return }
        start = point
        cursor = point
        if lesson == .wheel || lesson == .capture {
            arming = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                armed = true
            }
        }
    }

    private func move(_ point: CGPoint) {
        cursor = point
        if !armed && hypot(delta.width, delta.height) > 8 { arming?.cancel() }
    }

    private func finish(_ point: CGPoint, clicks: Int) {
        arming?.cancel()
        guard start != nil else { return }
        cursor = point
        if lesson == .collect && clicks == 1 { return }
        let ok = lesson.passes(delta: delta, armed: armed, clicks: clicks)
        result = ok
        if ok { completed.insert(lesson) }
    }
}

/// Route only the practice surface's own presses to AppKit. Gestures started
/// elsewhere still go to their original owner even when dragged into the sheet.
private struct PracticeArea: NSViewRepresentable {
    let tap: EventTapController
    let down: (CGPoint, Int) -> Void
    let drag: (CGPoint) -> Void
    let up: (CGPoint, Int) -> Void

    func makeNSView(context: Context) -> Area {
        let area = Area()
        area.tap = tap
        tap.passToPractice = { [weak area] type, event in area?.route(type, event) == true }
        return area
    }
    func updateNSView(_ view: Area, context: Context) {
        view.down = down
        view.drag = drag
        view.up = up
    }
    static func dismantleNSView(_ view: Area, coordinator: ()) { view.tap?.passToPractice = nil }

    final class Area: NSView {
        weak var tap: EventTapController?
        var down: ((CGPoint, Int) -> Void)?
        var drag: ((CGPoint) -> Void)?
        var up: ((CGPoint, Int) -> Void)?
        private var active: Set<Int64> = []
        override var isFlipped: Bool { true }

        func route(_ type: CGEventType, _ event: CGEvent) -> Bool {
            switch type {
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                let button = event.getIntegerValueField(.mouseEventButtonNumber)
                active.remove(button)
                guard let window, window.isKeyWindow, window.isVisible,
                      !isHiddenOrHasHiddenAncestor, button <= 2,
                      bounds.contains(convert(window.convertPoint(fromScreen: RegionCapture.appKitPoint(event.location)), from: nil)) else { return false }
                active.insert(button)
                return true
            case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                return active.contains(event.getIntegerValueField(.mouseEventButtonNumber))
            case .leftMouseUp, .rightMouseUp, .otherMouseUp:
                return active.remove(event.getIntegerValueField(.mouseEventButtonNumber)) != nil
            default: return false
            }
        }

        private func location(_ e: NSEvent) -> CGPoint {
            let p = convert(e.locationInWindow, from: nil)
            return CGPoint(x: max(0, min(bounds.width, p.x)), y: max(0, min(bounds.height, p.y)))
        }
        override func mouseDown(with e: NSEvent) { down?(location(e), e.buttonNumber) }
        override func mouseDragged(with e: NSEvent) { drag?(location(e)) }
        override func mouseUp(with e: NSEvent) { up?(location(e), e.clickCount) }
        override func rightMouseDown(with e: NSEvent) { mouseDown(with: e) }
        override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
        override func rightMouseUp(with e: NSEvent) { mouseUp(with: e) }
        override func otherMouseDown(with e: NSEvent) { mouseDown(with: e) }
        override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
        override func otherMouseUp(with e: NSEvent) { mouseUp(with: e) }
    }
}
