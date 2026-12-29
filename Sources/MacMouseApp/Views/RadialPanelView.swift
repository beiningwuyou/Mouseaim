import MacMouseCore
import SwiftUI

/// Base the breakpoint on the space the split view actually gave us. Scaling
/// the wheel down would invalidate its drag coordinates and gesture preview.
struct RadialEditorLayout {
    static let wheelWidth = CGFloat(RadialWheelMath.defaultPanelDiameter)
    static let inspectorWidth: CGFloat = 300
    let inset: CGFloat
    let gap: CGFloat
    let stacked: Bool

    init(width: CGFloat, toolCount: Int = 0) {
        inset = width < 760 ? 18 : 24
        gap = width < 760 ? 16 : 22
        let previewWidth = max(Self.wheelWidth, CGFloat(toolCount) * RadialWheelMath.utilityWidth)
        stacked = width < previewWidth + Self.inspectorWidth + gap + 2 * inset
    }
}

struct RadialPanelView: View {
    @ObservedObject var appState: AppState
    @State private var picking: Destination?
    @State private var showingReset = false
    @State private var showingCopy = false
    @State private var showingTrigger = false
    @State var browserPreview = false
    @State private var visibleBrowserTools: [BrowserTool] = []
    @State private var sharedPosition = 0
    @State private var toolPosition = 0
    @State private var selectedBrowserID: String?
    @State private var showingBrowserTrial = false

    private enum Destination: Identifiable {
        case direction(Int), tool(Int)
        var id: Int {
            switch self {
            case .direction(let slot): slot
            case .tool(let position): 10 + position
            }
        }
    }

    private var context: PanelContext { perApp ? appState.selectedContext : browserPreview ? .browser : .global }
    private var perApp: Bool { appState.config.usesAppPanels }
    private var toolLimit: Int { perApp ? PanelLayout.maxWheelTools : ActionCatalog.dailyToolIDs.count }
    private var tools: [String] { perApp ? options.tools : appState.config.sharedTools }
    private var options: PanelOptions { appState.config.panelOptions(for: context) }
    private var layout: PanelLayout {
        if !perApp, browserPreview, appState.config.browserTools == nil {
            return appState.config.forBrowserWindow(visibleBrowserTools).panelLayout(for: .browser)
        }
        return appState.config.panelLayout(for: context)
    }
    private var fixedTools: [String] { perApp ? [] : appState.config.panelLayout(for: .global).tools }
    private var slots: [String] { appState.config.wheelSlots(for: context) }
    private var index: Int { min(7, max(0, appState.selectedSlot)) }
    private var sharedIndex: Int { min(sharedPosition, tools.count, toolLimit - 1) }
    private var toolIndex: Int { min(toolPosition, max(0, tools.count - 1)) }
    private var direction: String { ActionCatalog.radialSlotNames[index] }
    private func descriptor(_ id: String) -> ActionDescriptor {
        ActionCatalog.descriptor(for: id, customActions: appState.config.customActions)
    }

    var body: some View {
        GeometryReader { bounds in
            editor(RadialEditorLayout(width: bounds.size.width, toolCount: layout.tools.count), compact: bounds.size.height < 614)
        }
        .sheet(item: $picking) { destination in actionPicker(destination) }
        .sheet(isPresented: $showingBrowserTrial) {
            LiveRadialPanelSheet(appState: appState, context: .browser, previewLayout: layout)
        }
        .onChange(of: context) { toolPosition = 0 }
        .task { appState.refreshShortcutLibrary() }
        .alert(perApp ? "恢复「\(context.title)」的默认布局？" : "恢复默认的面板工具？", isPresented: $showingReset) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive) { appState.resetCurrentSection() }
        } message: {
            Text(perApp ? "圆盘和工具栏会恢复初始设置。其他面板和长按设置保持不变。" : "共用圆盘和浏览器工具栏会恢复默认设置。分应用布局保持不变。")
        }
        .alert("将「\(context.title)」布局应用到其他面板？", isPresented: $showingCopy) {
            Button("取消", role: .cancel) {}
            Button("应用到其他面板", role: .destructive) {
                for other in PanelContext.allCases where other != context {
                    appState.config.copyPanel(from: context, to: other)
                }
                appState.persistConfig(toast: "已将当前布局应用到所有面板")
            }
        } message: {
            let others = PanelContext.allCases.filter { $0 != context }.map(\.title).joined(separator: "」和「")
            Text("这会替换「\(others)」的圆盘动作和工具栏，包括隐藏状态和顺序。")
        }
    }

    private func editor(_ metrics: RadialEditorLayout, compact: Bool) -> some View {
        let columns = metrics.stacked
            ? AnyLayout(VStackLayout(alignment: .center, spacing: metrics.gap))
            : AnyLayout(HStackLayout(alignment: .top, spacing: metrics.gap))
        return ScrollView {
            VStack(alignment: .leading, spacing: compact ? 12 : 16) {
                header
                let up = appState.config.binding(for: .middle).holdUp
                if middleOpensPanel, up != "none" {
                    HStack {
                        Text("中键长按后上滑会使用「\(descriptor(up).title)」，触控板仍使用这里的布局。")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("更改…") {
                            appState.selectedButton = .middle
                            appState.selectSection(.keys)
                        }.buttonStyle(.link).accessibilityLabel("更改中键长按后上滑动作")
                    }
                    .font(.callout)
                }
                columns {
                    preview(stacked: metrics.stacked, compact: compact)
                    VStack(alignment: .leading, spacing: 16) {
                        contextPicker
                        if perApp {
                            actionSettings
                            toolSettings
                        } else if browserPreview {
                            BrowserToolsSettings(appState: appState, visibleTools: $visibleBrowserTools,
                                                 selectedTool: $selectedBrowserID)
                        } else {
                            sharedSettings
                        }
                    }
                    .frame(minWidth: RadialEditorLayout.inspectorWidth, maxWidth: .infinity, alignment: .topLeading)
                }
                Divider()
                HStack {
                    Spacer()
                    if perApp { Button("应用到其他面板…") { showingCopy = true } }
                    Button("恢复默认…") { showingReset = true }
                }
            }
            .frame(maxWidth: metrics.stacked ? 560 : 880)
            .padding(.horizontal, metrics.inset)
            .padding(.vertical, compact ? 16 : 24)
            .frame(maxWidth: .infinity)
        }
    }

    private var middleOpensPanel: Bool { appState.config.panelTriggerButton == .middle }
    private var trackpadEnabled: Bool { appState.config.preferences.trackpadPanelEnabled }

    var triggerTitle: String? {
        let delay = appState.config.preferences.holdDelayMs
        switch (middleOpensPanel, trackpadEnabled) {
        case (true, true): return "中键或三指长按 · \(delay) ms"
        case (true, false): return "长按中键 · \(delay) ms"
        case (false, true): return "三指长按 · \(delay) ms"
        case (false, false): return nil
        }
    }

    private var configureMiddleButton: some View {
        Button("设置中键长按…", systemImage: "computermouse") {
            appState.selectedButton = .middle
            appState.selectSection(.keys)
        }
        .buttonStyle(.borderless)
        .help("前往「按键与手势」，将中键长按设为「快捷面板」")
    }

    private var header: some View {
        HStack(spacing: 12) {
            Picker("布局", selection: Binding(
                get: { perApp },
                set: { appState.config.usesAppPanels = $0; appState.persistConfig() }
            )) {
                Text("所有应用共用").tag(false)
                Text("按应用设置").tag(true)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
            Spacer()
            if let triggerTitle {
                Button(triggerTitle, systemImage: trackpadEnabled ? "hand.tap" : "computermouse") {
                    showingTrigger = true
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(trackpadEnabled ? "调整触控板三指和鼠标中键共用的长按时长" : "调整长按中键的时长")
                .popover(isPresented: $showingTrigger) {
                    triggerSettings.frame(width: 306).padding(18)
                }
            } else {
                configureMiddleButton
            }
            // The wheel itself already has a try button in the middle.
            if perApp && !editingWheel && !layout.isEmpty {
                Divider().frame(height: 16)
                Button("试用面板", systemImage: "play.circle", action: tryPanel)
            }
        }
        .frame(minHeight: 30)
    }

    @ViewBuilder private var contextPicker: some View {
        if perApp {
            Picker("面板", selection: $appState.selectedContext) {
                ForEach(PanelContext.allCases) { context in Text(context.title).tag(context) }
            }.labelsHidden().pickerStyle(.segmented)
        } else {
            Picker("设置内容", selection: $browserPreview) {
                Text("系统圆盘").tag(false)
                Text("浏览器工具栏").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
        }
    }

    // Empty and hidden positions remain editable even when the live ring has no visible actions.
    private var editingWheel: Bool { perApp && options.showWheel }

    private func positionLabel(_ slot: Int) -> String {
        let name = ActionCatalog.radialSlotNames[slot]
        if options.hiddenSlots.contains(slot) && slots[slot] != "none" { return name + "（已隐藏）" }
        return layout.slots[slot] == "none" ? name + "（未分配）" : name
    }

    private var previewAction: (() -> Void)? {
        guard !layout.isEmpty else { return nil }
        return tryPanel
    }

    private func preview(stacked: Bool, compact: Bool) -> some View {
        let minHeight: CGFloat = if perApp && !editingWheel {
            stacked ? 136 : 248
        } else if stacked {
            RadialEditorLayout.wheelWidth + (layout.tools.isEmpty ? 8 : PanelLayout.wheelToolGap + RadialWheelMath.utilityHeight + 20)
        } else {
            compact ? 442 : 462
        }
        let stripWidth = CGFloat(layout.tools.count) * RadialWheelMath.utilityWidth
        return VStack(spacing: PanelLayout.wheelToolGap) {
            if !perApp {
                RadialWheel(
                    slots: layout.slots, customActions: appState.config.customActions,
                    selected: browserPreview ? nil : sharedIndex,
                    interaction: .edit(
                        select: selectShared, tryPanel: previewAction,
                        hide: removeTool, swap: swapShared
                    )
                )
            } else if editingWheel {
                RadialWheel(
                    slots: layout.slots, customActions: appState.config.customActions, selected: index,
                    interaction: .edit(select: selectSlot, tryPanel: previewAction, hide: hide, swap: swap),
                    hiddenActions: options.hiddenSlots.reduce(into: [:]) { names, slot in
                        if slots[slot] != "none" { names[slot] = descriptor(slots[slot]).title }
                    }
                ).id(context)
            } else if layout.isEmpty {
                VStack(spacing: 6) {
                    Text(perApp && !options.showTools ? "面板已隐藏" : "尚未添加工具").font(.headline)
                    Text(perApp && !options.showTools ? "打开方向圆盘或工具栏即可恢复。" : "添加工具后即可试用。")
                        .font(.callout)
                }.padding(16).macMouseMaterial()
            }
            if !perApp && !layout.tools.isEmpty {
                PanelTools(ids: layout.tools, customActions: [:],
                           selected: selectedBrowserID.flatMap { layout.tools.firstIndex(of: $0) }.map { $0 + layout.slots.count },
                           recording: false, offsetIndex: layout.slots.count, fixedPrefix: fixedTools.count,
                           perform: { selectedBrowserID = $0 }, reorder: reorderBrowserTool)
            } else if !layout.tools.isEmpty {
                PanelTools(ids: layout.tools, customActions: appState.config.customActions,
                           selected: toolIndex + layout.slots.count, recording: false, perform: { id in
                    if let position = tools.firstIndex(of: id) {
                        toolPosition = position
                        picking = .tool(position)
                    }
                }, reorder: reorderTool)
            }
        }
        .frame(minWidth: RadialEditorLayout.wheelWidth, maxWidth: stacked ? .infinity : max(425, stripWidth), minHeight: minHeight)
        .background { WheelBackdrop() }
    }

    private var actionSettings: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionToggle("方向圆盘", keyPath: \.showWheel)
            if options.showWheel {
                GroupBox {
                    VStack(spacing: 9) {
                        HStack {
                            Text("位置")
                            Spacer()
                            Picker("位置", selection: $appState.selectedSlot) {
                                ForEach(0..<8, id: \.self) { slot in
                                    Text(positionLabel(slot)).tag(slot)
                                }
                            }.labelsHidden()
                        }
                        Divider()
                        HStack {
                            Text("动作")
                            Spacer()
                            actionMenu
                            let hidden = options.hiddenSlots.contains(index) && slots[index] != "none"
                            Button {
                                if hidden { edit { $0.hiddenSlots.remove(index) } }
                                else { hide(index) }
                            } label: {
                                Image(systemName: hidden ? "eye.slash" : "eye")
                                    .frame(width: 28, height: 28).contentShape(Rectangle())
                            }
                            .disabled(slots[index] == "none").buttonStyle(.borderless)
                            .help(hidden ? "恢复这个方向" : "隐藏这个方向")
                            .accessibilityLabel(hidden ? "恢复\(direction)" : "隐藏\(direction)")
                        }
                    }.padding(7)
                }
            }
        }
    }

    private var actionMenu: some View {
        let current = descriptor(slots[index])
        let suggested = MacMouseConfiguration.default.wheelSlots(for: context)
        return Menu {
            Picker("常用动作", selection: Binding(get: { slots[index] }, set: { assign($0, to: .direction(index)) })) {
                if !suggested.contains(slots[index]), slots[index] != "none" {
                    Label(current.title, systemImage: current.symbolName).tag(slots[index])
                }
                ForEach(suggested, id: \.self) { id in
                    let action = descriptor(id)
                    Label(action.title, systemImage: action.symbolName).tag(id)
                }
                Text("未分配").tag("none")
            }.pickerStyle(.inline)
            Divider()
            shortcutMenu(for: .direction(index))
            Button("更多动作…", systemImage: "ellipsis.circle") { picking = .direction(index) }
        } label: {
            Label(current.title, systemImage: current.symbolName).lineLimit(1).truncationMode(.middle)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 182, alignment: .trailing)
        .help(current.title)
    }

    private func sectionToggle(_ name: String, keyPath: WritableKeyPath<PanelOptions, Bool>, count: Int? = nil) -> some View {
        HStack {
            Text(name).font(.headline)
            if let count {
                Text("\(count) / \(toolLimit)").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityLabel("已添加 \(count) 项，最多 \(toolLimit) 项")
            }
            Spacer()
            Toggle(name, isOn: Binding(get: { options[keyPath: keyPath] }, set: { value in
                edit { $0[keyPath: keyPath] = value }
            })).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }

    // A single inspector follows the selected position on the wheel. The
    // palette is independent of wheel order, so swap targets stay in place.
    private var sharedSettings: some View {
        let current = tools.indices.contains(sharedIndex) ? descriptor(tools[sharedIndex]) : nil
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: current?.symbolName ?? "plus")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.tint)
                        .frame(width: 38, height: 38)
                        .background(Color.accentColor.opacity(0.10), in: .rect(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("位置 \(sharedIndex + 1) / \(toolLimit)").font(.callout).foregroundStyle(.secondary)
                        Text(current?.title ?? "添加动作").font(.headline)
                            .lineLimit(1).truncationMode(.middle)
                            .help(current?.selectionHint ?? current?.title ?? "选择动作加入圆盘")
                            .accessibilityHint(current?.selectionHint ?? "")
                    }
                    Spacer(minLength: 0)
                    Button(current == nil ? "添加…" : "替换…") { picking = .tool(sharedIndex) }
                }
                Divider()
                HStack(spacing: 8) {
                    if current != nil { orderControls(sharedIndex) }
                    Spacer(minLength: 0)
                    shortcutMenu(for: .tool(sharedIndex))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(.quaternary.opacity(0.55), in: .rect(cornerRadius: 14))

            if !fixedTools.isEmpty {
                let names = fixedTools.map { "「" + descriptor($0).shortTitle + "」" }.joined(separator: "或")
                Text("长按唤出圆盘，移到下方的\(names)上松开即可。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("动作库").font(.headline)
                    Spacer()
                    if current != nil && tools.count < toolLimit {
                        Button("添加动作…") { picking = .tool(tools.count) }.buttonStyle(.link)
                    }
                    Button("自定义 Skill") { appState.selectSection(.skills) }.buttonStyle(.link)
                }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 6) {
                    ForEach(ActionCatalog.sharedToolChoices, id: \.self) { id in
                        paletteItem(id, active: id == current?.id)
                    }
                }
            }
        }
    }

    private func paletteItem(_ id: String, active: Bool) -> some View {
        let action = descriptor(id)
        let existing = tools.firstIndex(of: id)
        let empty = sharedIndex == tools.count
        let title = active ? "当前位置" : existing.map { "与位置 \($0 + 1) 交换" } ?? (empty ? "加入圆盘" : "替换当前动作")
        return Button {
            if !active { assign(id, to: .tool(sharedIndex)) }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: action.symbolName)
                    .foregroundStyle(active ? Color.accentColor : Color.secondary)
                    .frame(width: 18)
                Text(action.shortTitle).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                if active { Image(systemName: "checkmark").foregroundStyle(.tint).font(.callout.bold()) }
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(active ? Color.accentColor.opacity(0.11) : .primary.opacity(0.04),
                        in: .rect(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(empty && existing != nil)
        .help(action.title + " · " + title)
        .accessibilityLabel(action.title)
        .accessibilityHint(title)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var toolSettings: some View {
        VStack(alignment: .leading, spacing: 9) {
            sectionToggle("工具栏", keyPath: \.showTools, count: options.showTools ? tools.count : nil)
            if options.showTools {
                GroupBox {
                    VStack(spacing: 8) {
                        if !tools.isEmpty {
                            HStack {
                                Picker("工具", selection: Binding(get: { toolIndex }, set: { toolPosition = $0 })) {
                                    ForEach(Array(tools.enumerated()), id: \.element) { i, id in
                                        Text("\(i + 1) · \(descriptor(id).title)").tag(i)
                                    }
                                }
                                .labelsHidden()
                                .help("选择要替换的工具，也可在预览中拖动排序")
                                Button("替换…") { picking = .tool(toolIndex) }
                            }
                            Divider()
                        }
                        HStack(spacing: 8) {
                            if !tools.isEmpty { orderControls(toolIndex) }
                            Spacer()
                            Menu {
                                let choices = RadialWheelMath.utilityIDs + ["pinClipboard", "phrases", "localSkill", "quickSkills", "translateObject", "translateArea", "pageOCR"]
                                ForEach(choices.filter { !tools.contains($0) }, id: \.self) { id in
                                    let action = descriptor(id)
                                    Button(action.title, systemImage: action.symbolName) { assign(id, to: .tool(tools.count)) }
                                }
                                Divider()
                                shortcutMenu(for: .tool(tools.count))
                                Button("更多动作…", systemImage: "ellipsis.circle") { picking = .tool(tools.count) }
                            } label: {
                                Label("添加工具", systemImage: "plus")
                            }
                            .menuStyle(.borderlessButton).fixedSize()
                            .disabled(tools.count >= toolLimit)
                        }
                    }
                    .padding(7)
                }
            }
        }
    }

    private func orderControls(_ i: Int) -> some View {
        HStack(spacing: 2) {
            toolButton("前移", icon: "arrow.left") { reorderTool(i, i - 1) }
                .disabled(i == 0)
            toolButton("后移", icon: "arrow.right") { reorderTool(i, i + 1) }
                .disabled(i + 1 >= tools.count)
            Divider().frame(height: 14).padding(.horizontal, 5)
            toolButton("从面板移除", icon: "minus.circle") { removeTool(i) }
        }
        .buttonStyle(.borderless)
    }

    private func selectShared(_ i: Int) {
        let target = min(i, tools.count)
        if (!browserPreview && sharedIndex == target) || target == tools.count {
            picking = .tool(target)
        }
        browserPreview = false
        sharedPosition = target
    }

    private func removeTool(_ index: Int) {
        var ids = tools
        guard ids.indices.contains(index) else { return }
        ids.remove(at: index)
        if perApp { toolPosition = min(index, max(0, ids.count - 1)) }
        else { sharedPosition = min(index, ids.count); browserPreview = false }
        setTools(ids)
    }

    private func swapShared(_ source: Int, _ target: Int) {
        var ids = tools
        guard ids.indices.contains(source) else { return }
        if ids.indices.contains(target) { ids.swapAt(source, target) }
        else { ids.append(ids.remove(at: source)) }
        browserPreview = false
        sharedPosition = min(target, ids.count - 1)
        setTools(ids)
    }

    private func reorderBrowserTool(_ source: Int, _ target: Int) {
        let offset = fixedTools.count
        var ids = Array(layout.tools.dropFirst(offset))
        guard source != target, ids.indices.contains(source - offset), ids.indices.contains(target - offset) else { return }
        let id = ids.remove(at: source - offset)
        ids.insert(id, at: target - offset)
        selectedBrowserID = id
        appState.config.browserTools = ids
        appState.persistConfig()
    }

    private func toolButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .help(title)
        .accessibilityLabel(title)
    }

    private func reorderTool(_ source: Int, _ target: Int) {
        var ordered = tools
        guard source != target, ordered.indices.contains(source), ordered.indices.contains(target) else { return }
        let id = ordered.remove(at: source)
        ordered.insert(id, at: target)
        if perApp { toolPosition = target } else { sharedPosition = target }
        setTools(ordered)
    }

    private func setTools(_ ids: [String]) {
        if perApp { appState.config.setPanelTools(ids, for: context) }
        else { appState.config.sharedTools = ids }
        appState.persistConfig()
    }

    private func shortcutMenu(for target: Destination) -> some View {
        ShortcutBindingMenu(library: appState.shortcutLibrary) { item in
            let existing = appState.config.customActions.values.first {
                $0.type == .appleShortcut && $0.target == item.id
            }
            let id = existing?.id ?? "user-\(UUID().uuidString)"
            if existing == nil {
                appState.config.customActions[id] = CustomAction(id: id, name: item.name, type: .appleShortcut, target: item.id)
            }
            assign(id, to: target)
        }
    }

    private func actionPicker(_ destination: Destination) -> some View {
        let custom = appState.config.customActions
        var ids = ActionCatalog.assignableActionIDs(customActions: custom, excluding: ["panel"])
        let title: String, current: String
        switch destination {
        case .direction(let i):
            title = "设置\(ActionCatalog.radialSlotNames[i])的动作"
            current = slots[i]
            ids.append("none")
        case .tool(let i):
            if !perApp {
                ids = ActionCatalog.sharedToolChoices + custom.values.filter { $0.type == .appleShortcut }.map(\.id).sorted()
            }
            title = i < tools.count ? "替换工具" : "添加工具"
            current = i < tools.count ? tools[i] : ""
            if perApp || i >= tools.count { ids.removeAll { $0 != current && tools.contains($0) } }
        }
        return ActionPickerSheet(title: title, actionIDs: ids, currentActionID: current,
                                 customActions: custom) { id in
            assign(id, to: destination)
        }
    }

    private func edit(_ change: (inout PanelOptions) -> Void) {
        appState.config.editPanel(context, change)
        appState.persistConfig()
    }

    private func assign(_ id: String, to target: Destination) {
        switch target {
        case .direction(let i): appState.config.assignPanelAction(id, to: i, for: context)
        case .tool(let i):
            var tools = self.tools
            if let existing = tools.firstIndex(of: id), existing != i {
                if !perApp && tools.indices.contains(i) {
                    tools.swapAt(existing, i)
                    setTools(tools)
                    return
                }
                appState.showToast("这个工具已在面板中")
                return
            }
            if tools.indices.contains(i) { tools[i] = id }
            else if i == tools.count && tools.count < toolLimit { tools.append(id) }
            else { return }
            if perApp { toolPosition = i } else { sharedPosition = i }
            setTools(tools)
            return
        }
        appState.persistConfig()
    }

    private func selectSlot(_ i: Int) {
        appState.selectedSlot = i
        if slots[i] == "none" { picking = .direction(i) }
        else if options.hiddenSlots.contains(i) { edit { $0.hiddenSlots.remove(i) } }
        else if layout.slots[i] == "none" { picking = .direction(i) }
    }

    private func hide(_ i: Int) {
        appState.selectedSlot = i
        edit { $0.hiddenSlots.insert(i) }
    }

    private func swap(_ a: Int, _ b: Int) {
        appState.config.swapPanelSlots(a, b, for: context)
        appState.selectedSlot = b
        appState.persistConfig()
    }

    private var triggerSettings: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("长按唤出").font(.headline)
            GroupBox {
                PreferenceSlider(title: "长按时长", value: appState.preference(\.holdDelayMs),
                                 bounds: 200...800, step: 50, unit: " ms")
                    .padding(8)
            }
            Group {
                if trackpadEnabled {
                    Text("用三指按住触控板。长按时长与鼠标中键共用。")
                } else {
                    Text("长按中键唤出。可在「通用」中开启触控板三指长按。")
                }
                Text("移到动作上松开执行，移回原位松开取消。")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if !middleOpensPanel { configureMiddleButton }
        }
    }

    private func tryPanel() {
        guard !layout.isEmpty else { return }
        if !perApp && browserPreview { showingBrowserTrial = true }
        else { appState.presentedLiveRadialContext = context }
    }
}

struct LiveRadialPanelSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var appState: AppState
    let context: PanelContext
    var previewLayout: PanelLayout? = nil
    @State private var hoveredSlot: Int?
    @State private var result: String?
    private var layout: PanelLayout { previewLayout ?? appState.config.panelLayout(for: context) }
    private var height: CGFloat { layout.hasWheel ? 456 : 188 }
    private var width: CGFloat { max(406, layout.panelSize.width + 48) }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(appState.config.usesAppPanels ? "试用\(context.title)面板" : "试用快捷面板").font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }
            VStack(spacing: PanelLayout.wheelToolGap) {
                if layout.hasWheel {
                    RadialWheel(
                        slots: layout.slots,
                        customActions: appState.config.customActions,
                        selected: hoveredSlot.flatMap { $0 < layout.slots.count ? $0 : nil },
                        interaction: .rehearsal(finish: finish),
                        focusedToolTitle: layout.toolbarTitle(at: hoveredSlot, actions: appState.config.customActions)
                    )
                }
                PanelTools(ids: layout.tools, customActions: appState.config.customActions,
                           selected: hoveredSlot, recording: false, offsetIndex: layout.slots.count, rehearse: finish)
            }
            .frame(width: width, height: height)
            .background { WheelBackdrop() }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point): hoveredSlot = slot(at: point)
                case .ended: hoveredSlot = nil
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { hoveredSlot = slot(at: $0.location) }
                    .onEnded { finish(slot(at: $0.location)) }
            )
            VStack(spacing: 5) {
                Text(result ?? "按住左键，移到动作上松开")
                    .font(.body.weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
                Text("可连续试用，不会执行实际操作。点「关闭」结束。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(20).frame(width: width + 40)
    }

    private func slot(at point: CGPoint) -> Int? {
        guard (0..<width).contains(point.x), (0..<height).contains(point.y) else { return nil }
        let y = (height - layout.panelSize.height) / 2 + layout.centerOffset
        return RadialWheelMath.actionIndex(
            from: Point2D(x: width / 2, y: y), to: Point2D(x: point.x, y: point.y), layout: layout
        )
    }

    private func finish(_ index: Int?) {
        let actions = layout.slots + layout.tools
        guard let index, actions.indices.contains(index), actions[index] != "none" else {
            result = "本次选择已取消"
            return
        }
        let action = ActionCatalog.descriptor(for: actions[index], customActions: appState.config.customActions)
        result = "试用结果 · \(action.title)"
    }
}

/// Light and dark backgrounds from the design study. The real overlay uses the desktop underneath it.
struct WheelBackdrop: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { canvas, size in
            let dark = scheme == .dark
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * size.width, y: y * size.height)
            }
            func color(_ value: UInt32) -> Color {
                Color(red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
            }
            func paint(_ path: Path, _ colors: [UInt32], _ from: CGPoint, _ to: CGPoint) {
                canvas.fill(path, with: .linearGradient(Gradient(colors: colors.map(color)), startPoint: from, endPoint: to))
            }
            func ridge(_ start: CGFloat, _ end: CGFloat, _ first: CGPoint, _ last: CGPoint,
                       _ colors: [UInt32], _ from: CGPoint, _ to: CGPoint) {
                var path = Path()
                path.move(to: point(0, start))
                path.addCurve(to: point(1, end), control1: first, control2: last)
                path.addLine(to: point(1, 1))
                path.addLine(to: point(0, 1))
                path.closeSubpath()
                paint(path, colors, from, to)
            }
            let sky = Path(CGRect(origin: .zero, size: size))
            paint(sky, dark ? [0x091432, 0x37447D, 0xC47E99] : [0x76B5D6, 0xC5E1F6, 0xFFDEAB], point(0.5, 0), point(0.5, 0.65))
            canvas.fill(sky, with: .radialGradient(
                Gradient(colors: [color(dark ? 0xAF7BFB : 0xFFF2DB).opacity(0.88), .clear]),
                center: point(0.1, 0.32), startRadius: 5, endRadius: size.width * 0.65
            ))
            let sun = point(0.20, 0.27)
            canvas.fill(Path(ellipseIn: CGRect(x: sun.x - 19, y: sun.y - 19, width: 38, height: 38)), with: .color(.white.opacity(0.82)))
            ridge(0.42, 0.19, point(0.66, 0.61), point(0.65, 0.25),
                  dark ? [0x744CA4, 0x302859] : [0xFFB68D, 0xCD7A71], point(0.84, 0.2), point(0.93, 0.61))
            ridge(0.31, 0.52, point(0.36, 0.47), point(0.63, 0.20),
                  dark ? [0xC1779A, 0x50346B] : [0xFFD893, 0xEA715B], point(0.2, 0.31), point(0.15, 0.54))
            ridge(0.54, 0.39, point(0.38, 0.33), point(0.63, 0.67),
                  dark ? [0x775178, 0x222846] : [0xD36366, 0xFD9C72], point(0, 0.5), point(0.64, 0.64))
            ridge(0.72, 0.50, point(0.47, 0.58), point(0.34, 0.43),
                  dark ? [0x5A73A3, 0x202957] : [0x8EC3C9, 0x416E9A], point(0.2, 0.60), point(0.4, 0.75))
            ridge(0.61, 0.81, point(0.45, 0.58), point(0.58, 0.84),
                  dark ? [0x2D3566, 0x0E1537] : [0x426D91, 0x194B74], point(0.16, 0.62), point(0.5, 0.89))
            ridge(0.91, 0.62, point(0.52, 0.71), point(0.68, 0.83),
                  dark ? [0x283D69, 0x080F21] : [0x105577, 0x102C46], point(0.96, 0.63), point(0.92, 0.97))
        }
        .saturation(0.52)
        .overlay(Color(nsColor: .windowBackgroundColor).opacity(0.16))
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
