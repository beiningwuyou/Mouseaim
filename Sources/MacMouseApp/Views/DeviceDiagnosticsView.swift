import AppKit
import MacMouseCore
import SwiftUI

/// No event objects, coordinates, key codes or input payloads leave the callback.
struct InputSnapshot: Equatable {
    var lastButton: Int?
    var observed: Set<Int> = []
    var continuous: Bool?
    var contacts: Int?
    var peakContacts = 0
    var pressure: Int?
    var gesture: String?
    var action: String?
    var interruptions = 0

    mutating func observe(type: CGEventType, event: CGEvent) {
        guard event.getIntegerValueField(.eventSourceUserData) != SystemActionExecutor.syntheticEventTag else { return }
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            let raw = type == .leftMouseDown ? 0 : (type == .rightMouseDown ? 1 : event.getIntegerValueField(.mouseEventButtonNumber))
            guard (0..<64).contains(raw) else { return }
            lastButton = Int(raw) + 1
            observed.insert(Int(raw) + 1)
        case .scrollWheel:
            continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            interruptions += 1
        default:
            guard type.rawValue == NSEvent.EventType.gesture.rawValue || type.rawValue == NSEvent.EventType.pressure.rawValue,
                  let native = NSEvent(cgEvent: event) else { return }
            if native.type == .pressure {
                pressure = native.stage
            } else if native.type == .gesture {
                let touches = native.allTouches().filter { $0.type == .indirect }
                guard !touches.isEmpty else { return }
                contacts = touches.filter { NSTouch.Phase.touching.contains($0.phase) }.count
                peakContacts = max(peakContacts, contacts ?? 0)
            }
        }
    }
}

/// Publish on a timer instead of redrawing SwiftUI inside the input tap.
@MainActor
final class DiagnosticSession: ObservableObject {
    @Published private(set) var snapshot = InputSnapshot()
    private var latest = InputSnapshot()

    func reset() {
        latest = .init()
        snapshot = latest
    }

    func start(_ tap: EventTapController) async {
        tap.onInputSignal = { [weak self] type, event in
            self?.latest.observe(type: type, event: event)
        }
        tap.onRecognizedInput = { [weak self] gesture, action in
            self?.latest.gesture = gesture
            self?.latest.action = action
        }
        defer {
            tap.onInputSignal = nil
            tap.onRecognizedInput = nil
            reset()
        }
        while !Task.isCancelled {
            if latest != snapshot { snapshot = latest }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
        }
    }
}

struct DeviceDiagnosticsView: View {
    @ObservedObject var appState: AppState
    @StateObject private var session = DiagnosticSession()
    @Environment(\.dismiss) private var dismiss

    private var sample: InputSnapshot { session.snapshot }
    private var tap: EventTapController { appState.eventTapController }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "waveform.path.ecg").font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("设备诊断").font(.title2.bold())
                    Text("仅在此页显示输入信号，不记录键盘和指针位置。").foregroundStyle(.secondary)
                }
                Spacer()
                Button("重新检测", systemImage: "arrow.clockwise") {
                    appState.refreshPermissionsAndDevices()
                    tap.reconcileTapLifecycle(forceMaskRebuild: true)
                }.help("重新扫描设备并重连输入监听")
            }.padding(20)
            Divider()
            Form {
                Section("设备与监听") {
                    if appState.detectedDevices.isEmpty {
                        Label("未检测到外接鼠标，仍可检查触控板。", systemImage: "hand.tap")
                    }
                    ForEach(appState.detectedDevices) { device in
                        LabeledContent {
                            Text(device.transport.rawValue)
                        } label: {
                            Label(device.productName, systemImage: "computermouse")
                            Text("VID \(device.vidHex)  ·  PID \(device.pidHex)").monospacedDigit()
                        }
                    }
                    LabeledContent("辅助功能", value: appState.mouseAccess.label)
                    LabeledContent("增强状态", value: appState.enhancementSummary)
                    HStack {
                        indicator("鼠标", live: tap.tapIsLive)
                        Spacer()
                        indicator("右键", live: tap.secondaryClickIsLive)
                        Spacer()
                        indicator("三指面板", live: tap.trackpadIsLive)
                    }
                    if let reason = warning {
                        Label(reason, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                }
                Section {
                    HStack(spacing: 8) {
                        ForEach([MouseButtonID.left, .right, .middle, .back, .front]) { button in
                            let seen = sample.observed.contains(button.hidNumber)
                            Label("\(button.hidNumber) \(button.title)", systemImage: seen ? "checkmark.circle.fill" : "circle")
                                .font(.callout)
                                .foregroundStyle(seen ? Color.accentColor : Color.secondary)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    LabeledContent("最近按键", value: sample.lastButton.map { "按键 \($0)（系统编号 \($0 - 1)）" } ?? "等待按下")
                    LabeledContent("滚轮事件", value: sample.continuous.map { $0 ? "连续滚动" : "分格滚动" } ?? "等待滚动")
                    LabeledContent("触控板", value: touchSummary)
                    LabeledContent("识别的手势", value: sample.gesture ?? "等待手势")
                    LabeledContent("触发的动作", value: sample.action ?? "尚未触发")
                } header: { Text("实时输入") } footer: {
                    Text("手势仍会执行。被驱动接管的侧键和系统未上报的触点可能无法显示。")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Button("清空信号", action: session.reset)
                if sample.interruptions > 0 { Text("监听中断过 \(sample.interruptions) 次").foregroundStyle(.secondary) }
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(.borderedProminent)
            }.padding(16)
        }
        .frame(width: 570, height: 520)
        .task { if appState.monitorRuntime { await session.start(tap) } }
    }

    private func indicator(_ title: String, live: Bool) -> some View {
        Label("\(title) · \(live ? "运行中" : "未运行")", systemImage: live ? "checkmark.circle.fill" : "minus.circle")
            .foregroundStyle(live ? Color.green : Color.secondary).font(.callout)
    }

    private var touchSummary: String {
        let count = sample.contacts.map { "\($0) 指，最多 \(sample.peakContacts) 指" } ?? "等待触点"
        guard let pressure = sample.pressure else { return count }
        return count + " · " + (pressure == 0 ? "已松开" : (pressure == 1 ? "按下" : "深按"))
    }

    private var warning: String? {
        switch appState.eventTapStatus {
        case .permissionMissing, .limitedAccess: "请在「通用」允许辅助功能后重新检测。"
        case .tapUnavailable: "检查「通用」中的输入监控授权，再点「重新检测」。"
        case .ambiguousDevicesPaused(let reason): reason
        case .active(let warning): warning
        default: nil
        }
    }
}
