import MacMouseCore
import SwiftUI

struct KeysGesturesView: View {
    @ObservedObject var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingGestureTest = false
    @State private var editingGesture: MouseBindingTarget?
    private var button: MouseButtonID { appState.selectedButton }
    private var binding: KeyBinding { appState.config.binding(for: button) }
    private var showDesktopSpeed: Bool { button == .middle && binding.usesDesktopSwipe }

    // Center the compact form alongside the mouse, leaving longer forms scrollable.
    private var formHeight: CGFloat {
        switch button {
        case .middle: showDesktopSpeed ? 438 : 358
        case .right: 422
        case .left, .front, .back: 165
        }
    }

    var body: some View {
        GeometryReader { geo in
            let stacked = geo.size.width < 655
            HStack(spacing: 0) {
                if !stacked {
                    device(compact: false)
                        .padding(.leading, geo.size.width < 730 ? 12 : 22)
                        .padding(.trailing, 4)
                        .padding(.vertical, 16)
                        .frame(width: min(454, geo.size.width * 0.47))
                        .frame(maxHeight: .infinity)
                }
                settings(stacked: stacked, height: geo.size.height)
                    .padding(.top, stacked ? 0 : max(0, (geo.size.height - formHeight) / 2))
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: button)
            }
            .frame(maxWidth: 1020, maxHeight: .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(item: $editingGesture) { target in
            ActionPickerSheet(
                title: target.title,
                actionIDs: target.choices(in: appState.config),
                currentActionID: target.actionID(in: appState.config),
                customActions: appState.config.customActions,
                unassignedTitle: target.unassignedTitle(in: appState.config)
            ) { id in
                target.assign(id, to: appState)
            }
        }
        .sheet(isPresented: $showingGestureTest) {
            GestureTestSheet(appState: appState, button: button)
        }
    }

    private func editableRow(_ target: MouseBindingTarget) -> some View {
        let title = target.actionTitle(in: appState.config)
        return Button {
            editingGesture = target
        } label: {
            HStack(spacing: 8) {
                Image(systemName: target.symbol).foregroundStyle(.secondary).frame(width: 18)
                Text(target.gestureTitle).fixedSize()
                Spacer(minLength: 4)
                Text(title).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(target.gestureTitle)
        .accessibilityValue(title)
        .accessibilityHint("选择鼠标动作")
        .help("更改\(target.gestureTitle)动作，当前为\(title)")
    }

    private var deviceName: String {
        if appState.detectedDevices.count > 1 && appState.config.preferences.deviceScope == .allExternalMice {
            return "\(appState.detectedDevices.count) 台外接鼠标共用按键设置"
        }
        if let device = appState.primaryDevice {
            return device.isHarpeAce ? DeviceRegistry.marketingName : device.productName
        }
        if button == .right { return "触控板双指点按" }
        return appState.config.preferences.deviceScope == .harpeAceOnly ? DeviceRegistry.marketingName : "外接鼠标"
    }

    private func row(_ label: String, _ symbol: String, _ value: String) -> some View {
        LabeledContent {
            Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
        } label: {
            Label {
                Text(label)
            } icon: {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            }
        }
        .padding(.vertical, 4)
    }

    private func device(compact: Bool) -> some View {
        VStack(spacing: compact ? 8 : 18) {
            HarpeAceDiagramView(selectedButton: $appState.selectedButton)
                .frame(maxWidth: 418, maxHeight: compact ? 232 : 366)
            VStack(spacing: 5) {
                Text(deviceName).font(.headline).lineLimit(1).truncationMode(.middle).help(deviceName)
                MouseRuntimeStatus(appState: appState)
            }
        }
    }

    private func settings(stacked: Bool, height: CGFloat) -> some View {
        Form {
            if stacked {
                device(compact: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: min(288, max(194, height - 300)))
                    .listRowBackground(Color.clear)
            }
            Section {
                switch button {
                case .left:
                    row("单击、长按和拖动", "cursorarrow.click", "系统默认")
                case .right:
                    row("单击", "cursorarrow.click", "系统菜单")
                    Toggle("双击收集到中转站", isOn: appState.preference(\.doubleRightClickToCollect))
                        .disabled(!appState.config.preferences.fileBasketEnabled)
                    Toggle("长按后拖动框选", isOn: appState.preference(\.rightHoldCaptureEnabled))
                    Picker("移动容差", selection: appState.preference(\.rightDragThreshold)) {
                        Text("标准 · 5 点").tag(5)
                        Text("较高 · 8 点").tag(8)
                        Text("高 · 12 点").tag(12)
                    }
                    .help("提高容差可减少手指轻微移动时误触发拖动。此设置也会影响双击判定。")
                case .middle:
                    editableRow(.middleClick)
                    editableRow(.middleHold)
                    editableRow(.middleUp)
                    editableRow(.middleLeft)
                    editableRow(.middleRight)
                case .front, .back:
                    editableRow(button == .front ? .frontClick : .backClick)
                }
            } header: {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(button.title).font(.title2.weight(.semibold)).foregroundStyle(.primary)
                        .help("按键 \(button.hidNumber)")
                    Spacer()
                    if button == .right || button == .middle {
                        Button("试用手势", systemImage: "play.circle") { showingGestureTest = true }
                            .buttonStyle(.borderless)
                            .help("模拟手势，不影响当前桌面")
                            .disabled(button == .right && !appState.config.preferences.rightHoldCaptureEnabled)
                    }
                }.padding(.bottom, 9)
            } footer: {
                if button == .middle, binding.holdUp != "none" {
                    if binding.hold == "panel" {
                        Text("上滑动作只替换鼠标中键圆盘的顶部，触控板布局不变。")
                    } else if binding.hold != "none" {
                        Text("原地松开执行长按动作，上滑后松开只执行上滑动作。")
                    }
                }
                if !showDesktopSpeed { relatedActions }
            }
            if button == .right {
                Section("鼠标与触控板双指点按") {
                    VStack(alignment: .leading, spacing: 4) {
                        if !appState.config.preferences.fileBasketEnabled {
                            Text("中转站已停用。")
                        } else if appState.config.preferences.doubleRightClickToCollect {
                            Text("允许收集的位置会等待双击。")
                        }
                        Text("轻点右键打开系统菜单。")
                    }
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("收集来源与侧键…") { appState.selectSection(.basket) }
                        Button("应用规则…") { appState.selectSection(.rules) }
                    }
                    .buttonStyle(.link)
                }
                .font(.callout)
            }
            if appState.config.preferences.fileBasketEnabled,
               appState.config.preferences.collectButton.button == button {
                Section {
                    Text("在已启用收集的来源中，单击此键优先收集到中转站。")
                        .fixedSize(horizontal: false, vertical: true)
                    Button("查看收集设置…") { appState.selectSection(.basket) }
                        .buttonStyle(.link)
                }
            }
            if showDesktopSpeed {
                Section {
                    PreferenceSlider(title: "切换速度", value: Binding(
                        get: { binding.desktopSpeed },
                        set: { speed in
                            appState.config.keys[.middle]?.desktopSpeed = speed
                            appState.persistConfig()
                        }
                    ), bounds: 40...200, step: 10, unit: "%", sliderWidth: 130)
                } header: {
                    Text("桌面切换")
                } footer: {
                    relatedActions
                }
            }
        }
        .formStyle(.grouped).scrollContentBackground(.hidden).padding(.trailing, stacked ? 0 : 8)
    }

    private var relatedActions: some View {
        HStack(spacing: 16) {
            switch button {
            case .middle:
                if binding.hold == "panel" {
                    Button("快捷面板…") { appState.selectSection(.panel) }
                }
                Button("长按时长…") { appState.selectSection(.general) }
                if binding != MacMouseConfiguration.default.binding(for: .middle) {
                    Button("恢复默认", action: appState.resetCurrentSection)
                        .help("恢复中键的五项手势和桌面切换速度")
                }
            case .right:
                Button("长按时长…") { appState.selectSection(.general) }
                if appState.screenCaptureAllowed {
                    Button("截图设置", systemImage: "viewfinder") { appState.selectSection(.capture) }
                } else {
                    Button("允许截屏…", action: appState.requestScreenCapture)
                }
            case .front, .back:
                if binding.click != MacMouseConfiguration.default.binding(for: button).click {
                    Button("恢复默认", action: appState.resetCurrentSection)
                }
            case .left: EmptyView()
            }
        }
        .buttonStyle(.link)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 5)
    }
}

struct MouseRuntimeStatus: View {
    @ObservedObject var appState: AppState

    var body: some View {
        HStack(spacing: 7) {
            switch appState.eventTapStatus {
            case .active:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text("增强已开启")
                if appState.config.preferences.deviceScope == .allExternalMice {
                    Text("· 全部外接鼠标")
                } else if let device = appState.primaryDevice {
                    Text("· \(device.transport.rawValue)")
                }
            case .inactive:
                if appState.mousePaused {
                    Label("鼠标与触控板已暂停", systemImage: "pause.circle")
                    Button("恢复鼠标与触控板", action: appState.toggleMousePause)
                } else {
                    Label(appState.enhancementSummary, systemImage: "pause.circle")
                    if !appState.config.preferences.enabled {
                        Button("恢复全部增强", action: appState.requestGlobalToggle)
                    }
                }
            case .permissionMissing, .limitedAccess:
                Label(appState.primaryDevice == nil ? "待授权，仅可试用" : "鼠标已连接 · 手势待授权", systemImage: "lock")
                Button("检查权限", action: showSettings)
            case .deviceDisconnected:
                if appState.primaryDevice != nil {
                    Label("仅对 ROG 龙鳞 Ace 生效", systemImage: "computermouse")
                    Button("更改范围", action: showSettings)
                } else if appState.eventTapController.secondaryClickIsLive {
                    Label("未连接鼠标，触控板手势可用", systemImage: "hand.tap")
                } else {
                    Label("未连接鼠标，可离线设置", systemImage: "computermouse")
                }
            case .ambiguousDevicesPaused:
                Label("多台鼠标已连接，鼠标增强暂停", systemImage: "pause.circle")
                Button("更改范围", action: showSettings)
            case .tapUnavailable:
                Label("鼠标监听未启动", systemImage: "exclamationmark.triangle")
                Button("检查状态", action: showSettings)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .buttonStyle(.link)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func showSettings() {
        appState.selectSection(.general)
        appState.refreshPermissionsAndDevices()
    }
}

struct GestureTestSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var appState: AppState
    let button: MouseButtonID

    @State private var currentDesktop = 1
    @State private var activeStageAction = ""
    @State private var statusLine = ""
    @State private var badgeLabel = "在这里按下并拖动"
    @State private var panOffset: CGSize = .zero

    // An isolated recognizer drives the miniature desktops. No output is sent to macOS.
    @State private var engine = MouseGestureEngine()
    @State private var motion = DesktopSwipeMotion()
    @State private var swipeFraction: CGFloat = 0
    @State private var pageWidth: CGFloat = 490
    @State private var pressed = false
    @GestureState private var tracking = false
    @State private var holdTask: Task<Void, Never>?
    @State private var previewArea: CGRect?

    private var binding: KeyBinding { appState.config.binding(for: button) }
    private var testConfig: MacMouseConfiguration {
        var config = appState.config
        config.preferences.enabled = true
        return config
    }

    private var instructions: String {
        if binding.hold == "region" {
            return "原地按住 \(appState.config.preferences.holdDelayMs) 毫秒后拖动。试用不会截屏或改变剪贴板。"
        }
        if button == .middle, binding.holdUp != "none" {
            return "按住 \(testConfig.preferences.holdDelayMs) 毫秒后向上滑动。也可直接左右拖动。"
        }
        if binding.drag == "spaces", binding.left == "prev", binding.right == "next" {
            return "左右拖动切换模拟桌面。拖回起点再松开可取消。"
        }
        if button == .middle {
            return "单击、长按或左右拖动，查看对应动作。拖回起点松开可取消。"
        }
        return "长按 \(appState.config.preferences.holdDelayMs) 毫秒 · 拖动阈值 \(appState.config.preferences.dragThresholdPx) px"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("试用手势 · \(button.title)")
                .font(.title3.bold())
            Text("在下方用左键模拟\(button.title)。试用不会影响实际桌面。")
                .foregroundStyle(.secondary)
            GeometryReader { geo in
                ZStack {
                    Color.black
                    ForEach(0..<3, id: \.self) { index in
                        desktop(index)
                            .frame(width: geo.size.width, height: geo.size.height)
                            .clipped()
                            .offset(x: (CGFloat(index - currentDesktop) + swipeFraction) * (geo.size.width + 4))
                            .accessibilityHidden(index != currentDesktop)
                    }
                }
            }
            .frame(height: 248)
            .onGeometryChange(for: CGFloat.self) { $0.size.width + 4 } action: { pageWidth = $0 }
            .overlay {
                if let area = previewArea {
                    Rectangle().fill(.white.opacity(0.15))
                        .stroke(.white, lineWidth: 1)
                        .frame(width: area.width, height: area.height)
                        .position(x: area.midX, y: area.midY)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) { badge.padding(.bottom, 12) }
            .clipShape(.rect(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($tracking) { _, state, _ in state = true }
                    .onChanged { value in updatePreview(value) }
                    .onEnded { value in endPreview(value) }
            )
            .onChange(of: tracking) { _, isTracking in
                if !isTracking && pressed { resetPreview() }
            }
            Text(statusLine.isEmpty ? instructions : statusLine)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(22)
        .frame(width: 530)
        .onDisappear { resetPreview() }
    }

    @ViewBuilder private var badge: some View {
        let message = Text(badgeLabel)
            .font(.headline)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        message.controlSurface(in: Capsule())
    }

    private func desktop(_ index: Int) -> some View {
        let action = index == currentDesktop ? activeStageAction : ""
        let showsWindows = action == "mission" || action == "expose"
        return ZStack {
            LinearGradient(colors: desktopGradientColors(index), startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack {
                if action == "mission" {
                    HStack(spacing: 10) {
                        ForEach(0..<3, id: \.self) { idx in
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(spaceChipColor(idx))
                                .frame(width: 82, height: 42)
                                .overlay(Text("桌面 \(idx + 1)").font(.caption.bold()).foregroundStyle(.white))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(.white, lineWidth: currentDesktop == idx ? 2 : 0.8)
                                }
                        }
                    }
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial.opacity(0.45))
                    .transition(.move(edge: .top))
                } else {
                    Text("桌面 \(index + 1)")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.top, 16)
                }
                Spacer()
            }
            HStack(spacing: showsWindows ? 12 : -36) {
                miniWindow(title: "访达", accent: .blue, icon: "folder")
                if action == "expose" {
                    miniWindow(title: "访达 · 窗口 2", accent: .blue, icon: "folder")
                } else if index == 0 {
                    miniWindow(title: "日历", accent: .red, icon: "calendar")
                } else if index == 2 {
                    miniWindow(title: "邮件", accent: .indigo, icon: "envelope")
                } else {
                    miniWindow(title: "备忘录", accent: .orange, icon: "doc.text")
                }
                if showsWindows {
                    miniWindow(title: "预览", accent: .purple, icon: "photo")
                }
            }
            .scaleEffect(showsWindows ? 0.86 : 1)
            .offset(x: panOffset.width * 0.25, y: (action == "mission" ? 16 : 0) + panOffset.height * 0.25)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: action)
    }

    private func updatePreview(_ value: DragGesture.Value) {
        if !pressed {
            previewArea = nil
            pressed = true
            badgeLabel = "已按下"
            activeStageAction = ""
            statusLine = instructions
            show(engine.handleMouseDown(
                button: button, at: Point2D(x: 0, y: 0),
                nowMs: ProcessInfo.processInfo.systemUptime * 1000, config: testConfig, appContext: .init()
            ))
        }
        let point = Point2D(x: value.translation.width, y: value.translation.height)
        show(engine.handleMouseMovedOrDragged(button: button, at: point, config: testConfig))
        if case .selectingRegion = engine.state {
            previewArea = CGRect(origin: value.startLocation, size: value.translation).standardized
        }
        if case let .dragging(_, _, _, "dirs", direction?, _, _) = engine.state {
            activeStageAction = binding.action(for: direction)
            badgeLabel = title(activeStageAction)
            statusLine = "\(direction.title)拖动 · \(badgeLabel)"
        }
    }

    private func endPreview(_ value: DragGesture.Value) {
        guard pressed else { return }
        pressed = false
        holdTask?.cancel()
        let point = Point2D(x: value.translation.width, y: value.translation.height)
        switch engine.state {
        case .idle, .passingThroughNativeDrag: badgeLabel = "系统默认"
        case .pressed: badgeLabel = "未分配"
        case .holdingPanel, .middleHeld: badgeLabel = "已取消"
        case .suppressedAfterMove, .dragging(_, _, _, "dirs", _, _, _):
            badgeLabel = "已取消"
            activeStageAction = ""
        default: break
        }
        show(engine.handleMouseUp(button: button, at: point, config: testConfig,
                                  nowMs: ProcessInfo.processInfo.systemUptime * 1000))
        panOffset = .zero
        statusLine = engine.lastReleaseWasHoldUp ? "长按后上滑 · \(badgeLabel)" : "模拟结果 · \(badgeLabel)"
    }

    private func resetPreview() {
        previewArea = nil
        pressed = false
        holdTask?.cancel()
        _ = engine.reset()
        panOffset = .zero
        swipeFraction = 0
        activeStageAction = ""
        badgeLabel = "在这里按下并拖动"
        statusLine = ""
    }

    private func title(_ action: String) -> String {
        ActionCatalog.descriptor(for: action, customActions: appState.config.customActions).title
    }

    private func show(_ outputs: [GestureEngineOutput]) {
        for output in outputs {
            switch output {
            case .beginCapture, .continueCaptureWithPrimary:
                badgeLabel = "拖动框选"
            case .setRecordingIntent(let recording):
                badgeLabel = recording ? "录制选区" : "框选截图"
            case .updateCapture(let point):
                badgeLabel = "\(Int(abs(point.x))) × \(Int(abs(point.y)))"
            case .finishCapture:
                badgeLabel = "框选完成"
            case .cancelCapture:
                previewArea = nil
                badgeLabel = "已取消框选"
            case let .spaceSwipe(phase, displacement):
                updateSwipe(phase, displacement: -displacement)
            case let .scheduleHoldTimer(token, delayMs):
                holdTask?.cancel()
                holdTask = Task { @MainActor in
                    do { try await Task.sleep(for: .milliseconds(delayMs)) } catch { return }
                    guard pressed else { return }
                    show(engine.handleHoldTimerFired(token: token, config: testConfig))
                    if case .regionArmed = engine.state { statusLine = "现在拖动即可框选，直接松开仍是右键点按。" }
                    if button == .middle, binding.holdUp != "none" {
                        badgeLabel = "向上滑动"
                        statusLine = "上滑后松开可试用「\(title(binding.holdUp))」。"
                    }
                }
            case .cancelHoldTimer:
                holdTask?.cancel()
            case let .executeAction(action, _):
                badgeLabel = title(action)
                activeStageAction = action
                if action == "prev" { currentDesktop = max(0, currentDesktop - 1) }
                if action == "next" { currentDesktop = min(2, currentDesktop + 1) }
                if pressed { statusLine = "长按 · \(badgeLabel)" }
            case let .panDelta(dx, dy):
                panOffset.width += dx
                panOffset.height += dy
                badgeLabel = "自由平移"
                statusLine = "水平 \(Int(panOffset.width)) px，垂直 \(Int(panOffset.height)) px"
            case .openRadialPanel:
                // A configured upward gesture needs the same press and release
                // in this sheet, so don't dismiss it halfway through the drag.
                if binding.holdUp == "none" {
                    dismiss()
                    appState.presentedLiveRadialContext = appState.selectedContext
                }
            case .updateRadialPanelHighlight(let index):
                guard let layout = engine.activePanelLayout else { break }
                let actions = layout.slots + layout.tools
                badgeLabel = if let index, actions.indices.contains(index) { title(actions[index]) } else { "松开取消" }
            case .replayNativeClick, .beginNativeDrag:
                badgeLabel = "系统默认"
            case .passThrough, .consume, .closeRadialPanel:
                break
            }
        }
    }

    private func updateSwipe(_ phase: DesktopSwipePhase, displacement: Double) {
        if phase == .began { motion = DesktopSwipeMotion(pageWidth: pageWidth, speedPercent: binding.desktopSpeed) }
        let offset = motion.update(displacement: displacement, time: ProcessInfo.processInfo.systemUptime)
        let target = currentDesktop + (displacement < 0 ? 1 : -1)
        let atEdge = !(0...2).contains(target)
        let willSwitch = !atEdge && motion.shouldSwitch
        switch phase {
        case .began, .changed:
            swipeFraction = atEdge ? offset * 0.12 : offset
            if atEdge && abs(displacement) > 6 {
                badgeLabel = target < 0 ? "已是第一个桌面" : "已是最后一个桌面"
            } else {
                badgeLabel = willSwitch ? "松开切换到桌面 \(target + 1)" : "松开取消"
            }
            statusLine = "拖回起点松开，可留在当前桌面。"
        case .ended, .cancelled:
            let commit = phase == .ended && willSwitch
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) {
                if commit { currentDesktop = target }
                swipeFraction = 0
            }
            badgeLabel = commit ? "桌面 \(currentDesktop + 1)" : "已取消切换"
        }
    }

    private func desktopGradientColors(_ index: Int) -> [Color] {
        switch index {
        case 0: return [Color(hex: 0x71ADE6), Color(hex: 0x3C7CC8), Color(hex: 0x244B8A)]
        case 2: return [Color(hex: 0xA89AF8), Color(hex: 0x6F5CD6), Color(hex: 0x3D358A)]
        default: return [Color(hex: 0xB8CFFE), Color(hex: 0x737CDB), Color(hex: 0x4454AD)]
        }
    }

    private func spaceChipColor(_ idx: Int) -> Color {
        switch idx {
        case 0: return Color(hex: 0x3596B5)
        case 2: return Color(hex: 0x9B5DC4)
        default: return Color(hex: 0x5677D9)
        }
    }

    private func miniWindow(title: String, accent: Color, icon: String) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Circle().fill(Color.red.opacity(0.8)).frame(width: 5, height: 5)
                Circle().fill(Color.yellow.opacity(0.85)).frame(width: 5, height: 5)
                Circle().fill(Color.green.opacity(0.8)).frame(width: 5, height: 5)
                Spacer()
                Text(title)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x293351))
                Spacer()
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Color(hex: 0xF3F5FA))

            ZStack {
                Color.white
                Image(systemName: icon)
                    .font(.system(size: 22))
                    .foregroundStyle(accent.opacity(0.75))
            }
            .frame(height: 82)
        }
        .frame(width: 144)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .shadow(color: Color.black.opacity(0.18), radius: 8, y: 4)
    }
}
