import AppKit
import MacMouseCore
import SwiftUI

struct BrowserToolsSettings: View {
    @ObservedObject var appState: AppState
    @Binding var visibleTools: [BrowserTool]
    @Binding var selectedTool: String?
    @State private var discovered: [String] = []
    @State private var pinned: [String] = []
    @State private var browsers: [NSRunningApplication] = []
    @State private var selected: pid_t = 0
    @State private var scanning = false
    @State private var refreshID = UUID()

    private var row: [String] {
        guard appState.config.browserTools == nil else { return appState.config.browserRow }
        return appState.config.forBrowserWindow(pinned.compactMap(BrowserTool.init(id:))).browserRow
    }
    private var choices: [String] {
        var seen = Set<String>()
        return (row + MacMouseConfiguration.browserDefaults + discovered).filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if !browsers.isEmpty {
                    Picker("读取窗口", selection: $selected) {
                        ForEach(browsers, id: \.processIdentifier) { browser in
                            Text(browser.localizedName ?? "浏览器").tag(browser.processIdentifier)
                        }
                    }.labelsHidden()
                } else {
                    Text("浏览器扩展").font(.headline)
                }
                Spacer(minLength: 0)
                Button(scanning ? "读取中…" : "读取扩展", systemImage: "arrow.clockwise", action: refresh)
                    .disabled(scanning)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("显示在工具栏").foregroundStyle(.secondary)
                    Spacer()
                    Text("\(row.count) / \(PanelLayout.maxWheelTools)").foregroundStyle(.secondary).monospacedDigit()
                }.font(.callout)
                GroupBox {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(choices, id: \.self) { id in
                                    option(id).id(id)
                                    if id != choices.last { Divider().padding(.leading, 34) }
                                }
                            }
                        }
                        .frame(height: min(246, CGFloat(choices.count) * 41))
                        .onChange(of: selectedTool) {
                            if let selectedTool { proxy.scrollTo(selectedTool) }
                        }
                    }
                }
            }
            if !scanning && discovered.contains(where: { !pinned.contains($0) }) {
                Text("要使用未固定的扩展，先在浏览器工具栏固定它，再点「读取扩展」。")
                    .font(.callout).foregroundStyle(.secondary)
            } else if !scanning && discovered.isEmpty {
                Text(browsers.isEmpty ? "请先打开浏览器窗口。" : "未读到扩展，请检查辅助功能权限或使用「扩展列表」。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .task(id: refreshID) {
            guard let browser = browsers.first(where: { $0.processIdentifier == selected }) else { return }
            scanning = true
            let tools = await BrowserToolbar.scan(pid: browser.processIdentifier)
            var installed: [BrowserTool] = []
            if let bundle = browser.bundleIdentifier,
               ["com.google.chrome", "com.microsoft.edgemac", "com.brave.browser", "org.chromium.chromium",
                "com.vivaldi.vivaldi", "company.thebrowser.browser"].contains(bundle.lowercased()),
               let family = BrowserFamily.match(bundle) {
                installed = await BrowserManifests.discover(family)
            }
            guard !Task.isCancelled else { return }
            visibleTools = tools
            pinned = tools.map(\.id)
            discovered = pinned + installed.map(\.id)
            scanning = false
        }
        .onAppear(perform: refresh)
        .onChange(of: selected) {
            selectedTool = nil
            pinned = []
            discovered = []
            visibleTools = []
            refreshID = UUID()
        }
    }

    private func option(_ id: String) -> some View {
        let item = ActionCatalog.descriptor(for: id, customActions: [:])
        let needsPin = BrowserTool(id: id) != nil && !pinned.contains(id)
        let position = row.firstIndex(of: id)
        return HStack(spacing: 9) {
            Toggle(isOn: Binding(get: { row.contains(id) }, set: { add in
                selectedTool = add ? id : nil
                save(add ? row + [id] : row.filter { $0 != id })
            })) {
                HStack(spacing: 8) {
                    BrowserToolIcon(action: item, size: 15)
                        .frame(width: 19).foregroundStyle(.secondary)
                    Text(item.title).lineLimit(1).truncationMode(.tail)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(!row.contains(id) && (needsPin || row.count >= PanelLayout.maxWheelTools))
            .help(item.title)
            Spacer(minLength: 0)
            if needsPin {
                Text("未固定").font(.callout).foregroundStyle(.secondary)
                    .help("先在浏览器的工具栏中固定此扩展，再点「读取扩展」。")
            }
            if let position {
                Menu {
                    Button("前移", systemImage: "arrow.left") { move(position, -1) }.disabled(position == 0)
                    Button("后移", systemImage: "arrow.right") { move(position, 1) }.disabled(position == row.count - 1)
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("移动\(item.title)")
                .help("调整位置，也可在预览中拖动排序")
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .background(selectedTool == id ? Color.accentColor.opacity(0.12) : Color.clear, in: .rect(cornerRadius: 8))
    }

    private func refresh() {
        guard appState.monitorRuntime else {
            pinned = row.filter { BrowserTool(id: $0) != nil }
            discovered = pinned
            return
        }
        browsers = NSWorkspace.shared.runningApplications.filter { BrowserFamily.match($0.bundleIdentifier) != nil }
        if !browsers.contains(where: { $0.processIdentifier == selected }) {
            selected = browsers.first?.processIdentifier ?? 0
        }
        discovered = []
        pinned = []
        visibleTools = []
        scanning = false
        refreshID = UUID()
    }

    private func move(_ index: Int, _ delta: Int) {
        var tools = row
        guard tools.indices.contains(index + delta) else { return }
        selectedTool = tools[index]
        tools.swapAt(index, index + delta)
        save(tools)
    }

    private func save(_ ids: [String]) {
        appState.config.browserTools = ids
        appState.persistConfig()
    }
}
