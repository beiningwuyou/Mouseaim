import AppKit
import MacMouseCore
import SwiftUI

struct ScrollSettingsView: View {
    @ObservedObject var appState: AppState
    @State private var preview = ScrollPreview()
    @State private var confirmingReset = false

    var body: some View {
        Form {
            Section {
                Toggle("平滑滚动", isOn: appState.preference(\.smoothScroll))
                PreferenceSlider(title: "滚动速度", value: appState.preference(\.scrollSpeed),
                                 bounds: 5...100, step: 5, unit: "%")
                PreferenceSlider(title: "滚动惯性", value: appState.preference(\.scrollInertia),
                                 bounds: 0...100, unit: "%")
                    .disabled(!appState.config.preferences.smoothScroll)
                Toggle("反转滚动方向", isOn: appState.preference(\.reverseScroll))
            } header: {
                HStack {
                    Text("滚轮")
                    Spacer()
                    Button("恢复默认…") { confirmingReset = true }
                        .help("恢复滚轮的默认设置")
                }
            }
            Section {
                SampleDocuments(preview: preview).frame(height: 170)
                HStack {
                    ControlGroup {
                        Button("向上试滚", systemImage: "chevron.up") { preview.nudge(-3, config: appState.config) }
                            .help("向上试滚三格")
                        Button("向下试滚", systemImage: "chevron.down") { preview.nudge(3, config: appState.config) }
                            .help("向下试滚三格")
                    }
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                    Spacer()
                    Button("回到中间", action: preview.center)
                }
            } header: {
                HStack {
                    Text("试滚")
                    Spacer()
                    if !appState.eventTapStatus.isRunning {
                        MouseRuntimeStatus(appState: appState)
                    }
                }
            }
        }
        .formStyle(.grouped).toggleStyle(.switch)
        .alert("恢复滚轮的默认设置？", isPresented: $confirmingReset) {
            Button("取消", role: .cancel) {}
            Button("恢复默认", role: .destructive, action: appState.resetCurrentSection)
        } message: {
            Text("平滑滚动、速度、惯性和滚动方向将恢复默认值。")
        }
        .onDisappear { preview.stop() }
        .onChange(of: appState.config.preferences) { preview.stop() }
    }
}

@MainActor private final class ScrollPreview {
    weak var view: NSScrollView?
    private let engine = SmoothScrollEngine()
    private var ticker: Task<Void, Never>?

    func center() {
        stop()
        guard let view, let doc = view.documentView else { return }
        scroll(to: (doc.bounds.height - view.contentSize.height) / 2)
    }

    private func scroll(to y: Double) {
        guard let view, let doc = view.documentView else { return }
        let maxY = max(0, doc.bounds.height - view.contentSize.height)
        view.contentView.scroll(to: NSPoint(x: 0, y: min(maxY, max(0, y))))
        view.reflectScrolledClipView(view.contentView)
    }

    func nudge(_ ticks: Double, config: MacMouseConfiguration) {
        var test = config
        test.preferences.enabled = true
        guard let view else { return }
        let start = view.contentView.bounds.minY
        switch engine.ingest(ScrollInput(deltaY: ticks, isContinuous: false), config: test, appContext: .init()) {
        case .passThrough: scroll(to: start + ticks * 28)
        case .emitImmediate(let y, _): scroll(to: start + y)
        case .enqueueSmooth:
            guard ticker == nil else { return }
            ticker = Task { @MainActor [weak self, weak view] in
                var position = start
                while !Task.isCancelled, view != nil,
                      let step = self?.engine.step(inertia: test.preferences.scrollInertia) {
                    position += step.deltaY
                    self?.scroll(to: position)
                    do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                }
                self?.ticker = nil
            }
        }
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        engine.reset()
    }
}

private struct SampleDocuments: NSViewRepresentable {
    let preview: ScrollPreview
    func makeNSView(context: Context) -> NSScrollView {
        let view = NSScrollView()
        view.hasVerticalScroller = true
        view.drawsBackground = false
        let names = ["项目素材", "设计说明", "会议记录", "灵感收集", "工作日志", "草稿"]
        let symbols = ["folder.fill", "doc.text", "doc.plaintext", "photo", "doc.text", "pencil.and.outline"]
        let rowCount = 35 // Center five complete rows within the preview.
        let rows = NSHostingView(rootView: VStack(spacing: 0) {
            ForEach(0..<rowCount, id: \.self) { index in
                let n = index % names.count
                HStack(spacing: 12) {
                    Text(String(format: "%02d", index + 1))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 22, alignment: .trailing)
                    Image(systemName: symbols[n]).foregroundStyle(n == 0 ? Color.accentColor : Color.secondary)
                        .frame(width: 18)
                    Text(names[n])
                    Spacer()
                }
                .padding(.horizontal, 12).frame(height: 34)
                .background(index.isMultiple(of: 2) ? Color.secondary.opacity(0.06) : Color.clear)
            }
        })
        rows.sizingOptions = []
        rows.frame = NSRect(x: 0, y: 0, width: 500, height: CGFloat(rowCount) * 34)
        rows.autoresizingMask = [.width]
        view.documentView = rows
        preview.view = view
        DispatchQueue.main.async { preview.center() }
        return view
    }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}
