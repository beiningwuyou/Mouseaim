import MacMouseCore
import SwiftUI

/// Animate the highlight alone. The label, hit area and selected action must
/// all stay under the pointer, even when it crosses multiple sectors quickly.
private struct RadialSelection<S: InsettableShape>: View {
    let shape: S
    let chosen: Bool
    let stopping: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let tint = stopping ? Color.red : Color.accentColor
        let increased = contrast == .increased
        shape.fill(Color(nsColor: .windowBackgroundColor).opacity(0.50))
            .overlay(shape.fill(tint.opacity(increased ? 0.20 : 0.13)))
            .overlay(shape.strokeBorder(increased ? Color.primary : tint.opacity(0.58), lineWidth: increased ? 1.5 : 1))
            .opacity(chosen ? 1 : 0)
            .scaleEffect(reduceMotion || chosen ? 1 : 0.90)
            .animation(reduceMotion ? nil : .easeOut(duration: chosen ? 0.13 : 0.08), value: chosen)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// One wheel for the settings editor, gesture rehearsal and the non-activating overlay.
/// The overlay ignores mouse events. Its selection comes exclusively from MouseGestureEngine.
struct RadialWheel: View {
    enum Interaction {
        case edit(select: (Int) -> Void, tryPanel: (() -> Void)?,
                  hide: (Int) -> Void, swap: (Int, Int) -> Void)
        case rehearsal(finish: (Int?) -> Void)
        case overlay
    }

    static let diameter = CGFloat(RadialWheelMath.defaultPanelDiameter)
    private var radius: CGFloat { RadialWheelMath.radius(slots.count) }
    private var step: Double { 360 / Double(max(1, slots.count)) }
    private func slotName(_ i: Int) -> String {
        slots.count == 8 ? ActionCatalog.radialSlotNames[i] : "第 \(i + 1) 项"
    }

    let slots: [String]
    let customActions: [String: CustomAction]
    let selected: Int?
    let interaction: Interaction
    var recording = false
    var hiddenActions: [Int: String] = [:]
    var focusedToolTitle: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var centerHover = false
    @FocusState private var focusedSlot: Int?
    @State private var rotation: Int?
    @State private var hover: Int?
    @State private var hideMenu: Int?
    @GestureState private var movement: DirectionMove?

    private struct DirectionMove {
        let source: Int
        let target: Int?
        let location: CGPoint
    }

    private func move(_ value: DragGesture.Value) -> DirectionMove? {
        guard hideMenu == nil,
              let source = RadialWheelMath.editorSlot(at: .init(x: value.startLocation.x, y: value.startLocation.y), count: slots.count),
              assigned(source) else { return nil }
        let target = RadialWheelMath.editorSlot(at: .init(x: value.location.x, y: value.location.y), count: slots.count)
        return DirectionMove(source: source, target: target == source ? nil : target, location: value.location)
    }

    // Keep the whole gesture inside the wheel. No pasteboard, external drop
    // destination or exported file type is involved.
    private var reorder: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .local)
            .updating($movement) { value, state, _ in state = move(value) }
            .onEnded { value in
                guard case .edit(_, _, _, let swap) = interaction,
                      let drag = move(value), let target = drag.target else { return }
                swap(drag.source, target)
            }
    }

    private func assigned(_ index: Int) -> Bool {
        slots.indices.contains(index) && slots[index] != "none"
    }

    private var activeSelection: Int? {
        guard let selected, assigned(selected) else { return nil }
        return selected
    }

    @ViewBuilder var body: some View {
        if case .edit = interaction {
            wheel.simultaneousGesture(reorder)
                .overlay {
                    if let drag = movement, assigned(drag.source) {
                        let item = ActionCatalog.descriptor(for: slots[drag.source], customActions: customActions)
                        Image(systemName: item.symbolName)
                            .font(.system(size: 19, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 42, height: 42)
                            .controlSurface(in: Circle())
                            .shadow(color: .black.opacity(0.13), radius: 4, y: 2)
                            .position(drag.location)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        } else {
            wheel
        }
    }

    private var wheel: some View {
        ZStack {
            center
                .frame(width: 108, height: 108)
            if let selected = activeSelection {
                // A small pointer follows the shortest arc. The highlighted
                // action itself must never drift away from its hit region.
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 14, height: 3)
                    .offset(y: -70)
                    .rotationEffect(.degrees(Double(rotation ?? selected) * step))
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            ForEach(slots.indices, id: \.self) { index in
                let angle = Double(index) * .pi * step / 180
                item(index)
                    .offset(x: radius * sin(angle), y: -radius * cos(angle))
            }
        }
        .frame(width: 338, height: 338)
        .controlSurface(in: Circle())
        .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
        .frame(width: Self.diameter, height: Self.diameter)
        .onChange(of: slots) {
            hideMenu = nil
            hover = nil
            rotation = activeSelection
        }
        .onChange(of: activeSelection) { previous, next in
            guard let next, let previous else {
                rotation = next
                return
            }
            // A reorder can change both the slots and the selection in one
            // transaction. Start at the actual pointer to avoid moving twice.
            let origin = rotation ?? previous
            let half = slots.count / 2
            let delta = next - origin % slots.count
            let steps = (delta + slots.count + half) % slots.count - half
            let motion: Animation? = reduceMotion ? nil : .easeOut(duration: 0.14)
            withAnimation(motion) { rotation = origin + steps }
        }
    }

    private var activeTitle: String? {
        guard let i = activeSelection else { return focusedToolTitle }
        if recording && ["record", "fullRecord"].contains(slots[i]) { return "停止录屏" }
        return ActionCatalog.descriptor(for: slots[i], customActions: customActions).title
    }

    private var centerStatus: some View {
        VStack(spacing: 4) {
            if let activeTitle {
                Text(activeTitle).font(.body.weight(.semibold))
                    .multilineTextAlignment(.center).lineLimit(2).truncationMode(.middle)
                Text("松开执行").font(.caption).foregroundStyle(Color.primary.opacity(0.82))
            } else {
                Image(systemName: "xmark").font(.body)
                Text("取消").font(.callout)
            }
        }
        .frame(width: 88, height: 76)
        .contentShape(Circle())
    }

    @ViewBuilder private var center: some View {
        switch interaction {
        case .overlay:
            centerStatus.accessibilityHidden(true)
        case .rehearsal(let finish):
            centerStatus
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("取消本次选择")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { finish(nil) }
        case .edit(_, let tryPanel, _, _):
            if let tryPanel {
                Button(action: tryPanel) {
                    VStack(spacing: 4) {
                        Image(systemName: "play.circle").font(.title2)
                        Text("试用").font(.callout)
                    }
                    .frame(width: 76, height: 76)
                    .background(.primary.opacity(centerHover ? 0.07 : 0), in: Circle())
                    .frame(width: 108, height: 108)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { centerHover = $0 }
                .help("试用面板")
                .accessibilityLabel("试用面板")
            } else {
                Text("暂无动作").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func label(_ action: ActionDescriptor, chosen: Bool) -> some View {
        let stop = action.symbolName == "stop.circle.fill"
        return VStack(spacing: 5) {
            Image(systemName: action.symbolName)
                .font(.system(size: 19, weight: chosen ? .medium : .regular))
                .foregroundStyle(stop ? Color.red : .primary)
                .frame(height: 23)
            Text(action.shortTitle)
                .font(.callout.weight(chosen ? .semibold : .regular))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .padding(.horizontal, 3)
        }
        .foregroundStyle(.primary)
        .frame(width: RadialWheelMath.directionDiameter, height: RadialWheelMath.directionDiameter)
        .background {
            RadialSelection(shape: Circle(), chosen: chosen, stopping: stop).padding(2)
        }
        .contentShape(Circle())
    }

    @ViewBuilder
    private func item(_ index: Int) -> some View {
        let stop = recording && ["record", "fullRecord"].contains(slots[index])
        let action = stop ? ActionDescriptor(id: slots[index], title: "停止录屏", symbolName: "stop.circle.fill")
            : assigned(index) ? ActionCatalog.descriptor(for: slots[index], customActions: customActions) : nil
        let direction = slotName(index)
        let title = action.map { "\(direction)，\($0.title)" }
            ?? hiddenActions[index].map { "恢复\(direction)的「\($0)」" }
            ?? "设置\(direction)的动作"
        switch interaction {
        case .edit(let select, _, let hide, let swap):
            let chosen = selected == index
            let button = Button {
                if hideMenu == nil { select(index) }
            } label: {
                Group {
                    if let action {
                        label(action, chosen: chosen)
                    } else {
                        Image(systemName: hiddenActions[index] == nil ? "plus" : "eye.slash")
                            .font(.body.weight(.medium))
                            .foregroundStyle(chosen ? Color.accentColor : Color.secondary)
                            .frame(width: 28, height: 28)
                            .background(.primary.opacity(chosen ? 0.12 : 0.06), in: Circle())
                            .frame(width: RadialWheelMath.directionDiameter, height: RadialWheelMath.directionDiameter)
                            .contentShape(Circle())
                    }
                }
                .background {
                    if hover == index && !chosen { Circle().fill(.primary.opacity(0.06)) }
                }
                .overlay {
                    if movement?.target == index { Circle().strokeBorder(Color.accentColor, lineWidth: 2) }
                }
                .opacity(movement?.source == index ? 0.35 : 1)
            }
            .buttonStyle(.plain)
            .focused($focusedSlot, equals: index)
            .onHover { inside in
                if inside { hover = index } else if hover == index { hover = nil }
            }
            .accessibilityLabel(title)
            .accessibilityAddTraits(chosen ? .isSelected : [])
            Group {
                if let action {
                    button
                        .onKeyPress(.leftArrow) {
                            guard index > 0 else { return .ignored }
                            swap(index, index - 1)
                            focusedSlot = index - 1
                            return .handled
                        }
                        .onKeyPress(.rightArrow) {
                            guard index + 1 < slots.count, slots.count == 8 || assigned(index + 1) else { return .ignored }
                            swap(index, index + 1)
                            focusedSlot = index + 1
                            return .handled
                        }
                        .help(slots.count > 8 ? "\(action.title) · 拖动交换，右键移除" : "\(action.title) · 拖动交换，长按或右键点按可隐藏")
                        .contextMenu {
                            Menu("交换位置") {
                                ForEach(slots.indices.filter { $0 != index }, id: \.self) { other in
                                    Button(slotName(other)) { swap(index, other) }
                                }
                            }
                            Button(slots.count > 8 ? "移除动作" : "隐藏方向", systemImage: slots.count > 8 ? "minus.circle" : "eye.slash") { hide(index) }
                        }
                        .simultaneousGesture(LongPressGesture(minimumDuration: 0.55, maximumDistance: 5)
                            .onEnded { _ in hideMenu = index })
                        .popover(isPresented: Binding(
                            get: { hideMenu == index },
                            set: { if !$0 && hideMenu == index { hideMenu = nil } }
                        )) {
                            Button(slots.count > 8 ? "移除动作" : "隐藏\(direction)", systemImage: "eye.slash") {
                                hideMenu = nil
                                hide(index)
                            }
                            .buttonStyle(.borderless)
                            .padding(12)
                        }
                        .accessibilityAction(named: slots.count > 8 ? "移除动作" : "隐藏方向") { hide(index) }
                } else {
                    button.help(hiddenActions[index] == nil ? "点按设置\(direction)的动作，或将其他动作拖到这里" : title)
                }
            }
        case .rehearsal(let finish):
            if let action {
                label(action, chosen: activeSelection == index)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { finish(index) }
            }
        case .overlay:
            if let action {
                label(action, chosen: activeSelection == index)
            }
        }
    }
}

/// A monogram distinguishes installed extensions without reading their
/// resources. Only the browser's extension list uses a puzzle glyph.
struct BrowserToolIcon: View {
    let action: ActionDescriptor
    var size: CGFloat = 19

    @ViewBuilder var body: some View {
        if let tool = BrowserTool(id: action.id), let initial = tool.shortName.first {
            Text(String(initial).uppercased())
                .font(.system(size: size * 0.67, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.65)
                .frame(width: size, height: size)
                .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .strokeBorder(lineWidth: max(1, size * 0.065)))
                .accessibilityHidden(true)
        } else {
            Image(systemName: action.symbolName)
                .font(.system(size: size))
                .accessibilityHidden(true)
        }
    }
}

extension ActionDescriptor {
    var selectionHint: String? {
        switch id {
        case "organize": "将选中的口述整理为编程任务，预览后再替换"
        case "quickSkills": "从已启用的 Skill 中选择"
        case "ai": "打开 AI 面板，选择 Skill 处理文本"
        case "clipboard": "打开剪贴板历史记录"
        case "commands": "选择并运行系统快捷指令"
        case "fullScreenshot": "截取当前屏幕"
        case "fullRecord": "开始或停止全屏录制"
        case "translateObject": "选中文字，或将指针移到图片上再长按"
        case "translateArea": "用左键框选要翻译的内容"
        case "pageOCR": "用左键框选，再拖选文字复制或翻译"
        default: nil
        }
    }
}

/// Keep each item's hit box aligned with RadialWheelMath.actionIndex.
struct PanelTools: View {
    let ids: [String]
    let customActions: [String: CustomAction]
    let selected: Int?
    let recording: Bool
    var offsetIndex = 8
    var perform: ((String) -> Void)? = nil
    var reorder: ((Int, Int) -> Void)? = nil
    var rehearse: ((Int?) -> Void)? = nil
    @State private var hover: Int?
    @FocusState private var focusedID: String?
    @GestureState private var drag: ToolDrag?

    private struct ToolDrag {
        let source: Int
        let target: Int
        let offset: CGFloat
    }

    @ViewBuilder var body: some View {
        if !ids.isEmpty {
            if reorder != nil && ids.count > 1 {
                strip.highPriorityGesture(reorderGesture)
            } else {
                strip
            }
        }
    }

    private var strip: some View {
        HStack(spacing: 0) {
            ForEach(Array(ids.prefix(PanelLayout.maxTools).enumerated()), id: \.element) { i, id in
                tool(id, at: i)
                    .offset(x: offset(for: i))
                    .zIndex(drag?.source == i ? 1 : 0)
            }
        }
        .controlSurface(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
        .onChange(of: ids) { hover = nil }
    }

    // Work in strip coordinates so dragging never exports a shortcut to the pasteboard.
    private func movement(_ value: DragGesture.Value) -> ToolDrag? {
        let width = RadialWheelMath.utilityWidth
        let start = Int(floor(value.startLocation.x / width))
        let target = Int(floor(value.location.x / width))
        guard ids.indices.contains(start), ids.indices.contains(target),
              (0..<RadialWheelMath.utilityHeight).contains(value.location.y) else { return nil }
        return ToolDrag(source: start, target: target, offset: value.translation.width)
    }

    private var reorderGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($drag) { value, state, _ in state = movement(value) }
            .onEnded { value in
                guard let move = movement(value), move.source != move.target else { return }
                reorder?(move.source, move.target)
            }
    }

    private func offset(for index: Int) -> CGFloat {
        guard let drag else { return 0 }
        if index == drag.source { return drag.offset }
        if drag.source < index && index <= drag.target { return -RadialWheelMath.utilityWidth }
        if drag.target <= index && index < drag.source { return RadialWheelMath.utilityWidth }
        return 0
    }

    private func tool(_ id: String, at index: Int) -> some View {
        let action = ActionCatalog.descriptor(for: id, customActions: customActions)
        let stop = recording && (id == "record" || id == "fullRecord")
        let highlighted = drag?.source ?? hover ?? focusedID.flatMap { ids.firstIndex(of: $0) } ?? selected.map { $0 - offsetIndex }
        let chosen = highlighted == index
        let title = stop ? "停止录屏" : action.title
        let label = VStack(spacing: 4) {
            Group {
                if stop {
                    Image(systemName: "stop.circle.fill").font(.system(size: 19, weight: .medium))
                } else {
                    BrowserToolIcon(action: action)
                }
            }
            .foregroundStyle(stop ? Color.red : Color.primary)
            .frame(height: 22)
            Text(stop ? "停止录屏" : action.shortTitle)
                .font(.callout.weight(chosen ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 3)
                .foregroundStyle(.primary)
        }
        .frame(width: RadialWheelMath.utilityWidth - 6, height: 54)
        .background {
            RadialSelection(shape: RoundedRectangle(cornerRadius: 17, style: .continuous), chosen: chosen, stopping: stop)
        }
        .frame(width: RadialWheelMath.utilityWidth, height: RadialWheelMath.utilityHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        return Group {
            if let perform, let reorder {
                Button { perform(id) } label: { label }
                    .buttonStyle(.plain)
                    .focused($focusedID, equals: id)
                    .onKeyPress(.leftArrow) {
                        guard index > 0 else { return .ignored }
                        reorder(index, index - 1)
                        return .handled
                    }
                    .onKeyPress(.rightArrow) {
                        guard index + 1 < ids.count else { return .ignored }
                        reorder(index, index + 1)
                        return .handled
                    }
                    .onHover { inside in
                        if inside { hover = index } else if hover == index { hover = nil }
                    }
                    .accessibilityLabel(title)
                    .accessibilityValue("第 \(index + 1) 项，共 \(ids.count) 项")
                    .accessibilityHint(offsetIndex == 8 ? "点按替换工具，按左右方向键排序" : "点按定位到工具栏设置，按左右方向键排序")
                    .accessibilityActions {
                        if index > 0 { Button("向左移动") { reorder(index, index - 1) } }
                        if index + 1 < ids.count { Button("向右移动") { reorder(index, index + 1) } }
                    }
            } else if let rehearse {
                label.accessibilityAddTraits(.isButton)
                    .accessibilityAction { rehearse(index + offsetIndex) }
            } else {
                label
            }
        }
        .help(action.selectionHint ?? title)
        .accessibilityAddTraits(selected == index + offsetIndex ? .isSelected : [])
    }
}

struct ShortcutBindingMenu: View {
    @ObservedObject var library: ShortcutLibrary
    let select: (AppleShortcut) -> Void
    var body: some View {
        Menu("绑定快捷指令", systemImage: "square.stack.3d.up") {
            if library.items.isEmpty {
                Text(library.loading ? "正在读取…" : (library.failed ? "读取失败" : "还没有快捷指令"))
            }
            ForEach(library.items) { item in
                Button(item.name) { select(item) }
            }
            Divider()
            Button("刷新列表", action: library.refresh)
            Button("打开「快捷指令」…", action: library.openApp)
        }
        .fixedSize()
    }
}
