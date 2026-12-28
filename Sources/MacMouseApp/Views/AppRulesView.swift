import AppKit
import MacMouseCore
import SwiftUI
import UniformTypeIdentifiers

struct AppRulesView: View {
    @ObservedObject var appState: AppState
    @State private var showingAddRule = false
    @State private var removal: AppRule?
    @State private var query = ""

    private var filteredRules: [AppRule] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return appState.config.rules.filter {
            term.isEmpty || $0.name.localizedCaseInsensitiveContains(term)
                || $0.bundleIdentifier?.localizedCaseInsensitiveContains(term) == true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                ActionSearchField(text: $query, prompt: "搜索应用名称或标识符")
                    .frame(height: 28)
                Button("添加应用", systemImage: "plus") { showingAddRule = true }
                    .help("为应用单独设置规则，未添加的应用沿用通用设置")
            }
            .padding(.bottom, 6)
            GeometryReader { space in
                if space.size.width < (appState.config.usesAppPanels ? 670 : 585) {
                    compactRules
                } else {
                    table
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .overlay {
                if appState.config.rules.isEmpty {
                    ContentUnavailableView("尚未添加应用", systemImage: "macwindow.badge.plus",
                        description: Text("添加应用后，可单独调整手势、滚动和快捷面板。"))
                } else if filteredRules.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .sheet(isPresented: $showingAddRule) {
            AddAppRuleSheet(appState: appState) { query = "" }
        }
        .alert("移除「\(removal?.name ?? "")」的规则？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { rule in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                appState.config.rules.removeAll { $0.id == rule.id }
                appState.persistConfig(toast: "已移除「\(rule.name)」规则")
            }
        } message: { _ in
            Text("此应用将恢复使用通用设置。")
        }
    }

    private var table: some View {
        Table(filteredRules) {
            TableColumn("应用") { rule in
                application(rule)
            }
            .width(min: 152, ideal: 224)
            TableColumn("鼠标手势") { rule in
                Toggle("\(rule.name)的鼠标手势", isOn: binding(rule, \.gestureEnabled))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .width(66)
            TableColumn("滚动增强") { rule in
                Toggle("\(rule.name)的滚动增强", isOn: binding(rule, \.scrollEnabled))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .width(66)
            TableColumn(appState.config.usesAppPanels ? "快捷面板" : "共用面板") { rule in
                panelActions(rule)
            }
            .width(appState.config.usesAppPanels ? 168 : 86)
            TableColumn("操作") { rule in
                removeButton(rule)
            }
            .width(46)
        }
        .tableStyle(.inset)
        .alternatingRowBackgrounds(.disabled)
    }

    // Preserve the native picker, toggles and trial command when a second
    // row is cheaper than a horizontally scrolling table of five columns.
    private var compactRules: some View {
        List(filteredRules) { rule in
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    application(rule)
                    Spacer(minLength: 4)
                    panelActions(rule).fixedSize()
                    removeButton(rule)
                }
                HStack(spacing: 26) {
                    Toggle("鼠标手势", isOn: binding(rule, \.gestureEnabled))
                        .accessibilityLabel("\(rule.name)的鼠标手势")
                    Toggle("滚动增强", isOn: binding(rule, \.scrollEnabled))
                        .accessibilityLabel("\(rule.name)的滚动增强")
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.leading, 42)
                .padding(.bottom, 10)
            }
        }
        .listStyle(.inset)
    }

    private func application(_ rule: AppRule) -> some View {
        HStack(spacing: 10) {
            AppIcon(bundleID: rule.bundleIdentifier)
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.name).lineLimit(1)
                if let identifier = rule.bundleIdentifier, !identifier.isEmpty,
                   (!query.isEmpty && !rule.name.localizedCaseInsensitiveContains(query))
                    || appState.config.rules.contains(where: { $0.id != rule.id && $0.name == rule.name }) {
                    Text(identifier)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .frame(minHeight: 46)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rule.name)
        .accessibilityValue(rule.bundleIdentifier ?? "")
        .help(rule.bundleIdentifier.map { "\(rule.name) · \($0)" } ?? rule.name)
    }

    private func panelActions(_ rule: AppRule) -> some View {
        HStack(spacing: 6) {
            if appState.config.usesAppPanels {
                Picker("\(rule.name)的快捷面板", selection: binding(rule, \.profile)) {
                    ForEach(PanelContext.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 126, alignment: .leading)
            }
            Button {
                appState.presentedLiveRadialContext = rule.profile
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "play.circle")
                    if !appState.config.usesAppPanels { Text("试用") }
                }
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(appState.config.usesAppPanels ? "试用\(rule.name)的快捷面板" : "试用\(rule.name)的共用面板")
            .help(appState.config.usesAppPanels ? "试用面板，不会执行实际动作" : "试用所有应用共用的面板，不会执行实际动作")
            .disabled(appState.config.panelLayout(for: rule.profile).isEmpty)
        }
    }

    private func removeButton(_ rule: AppRule) -> some View {
        Button { removal = rule } label: {
            Image(systemName: "minus.circle").frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel("移除\(rule.name)的规则")
        .help("移除规则，恢复通用设置")
    }

    // Rows can be filtered and disappear while a native control is still bound.
    private func binding<Value>(_ rule: AppRule, _ field: WritableKeyPath<AppRule, Value>) -> Binding<Value> {
        Binding(
            get: { (appState.config.rules.first { $0.id == rule.id } ?? rule)[keyPath: field] },
            set: { newValue in
                guard let index = appState.config.rules.firstIndex(where: { $0.id == rule.id }) else { return }
                appState.config.rules[index][keyPath: field] = newValue
                appState.persistConfig()
            }
        )
    }
}

private struct AppIcon: View {
    let bundleID: String?
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "macwindow").font(.title).foregroundStyle(.secondary)
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
        .onChange(of: bundleID, initial: true) {
            if let bundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                icon = NSWorkspace.shared.icon(forFile: url.path)
            } else {
                icon = nil
            }
        }
    }
}

private struct AddAppRuleSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var appState: AppState
    let onAdded: () -> Void

    @State private var name = ""
    @State private var bundleID = ""
    @State private var profile: PanelContext = .global
    @State private var warning = ""
    @State private var choosingApp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("添加应用规则").font(.title3.bold())
            Form {
                LabeledContent("应用名称") {
                    HStack {
                        TextField("例如 Obsidian", text: $name).labelsHidden()
                        Button("选择应用…") { choosingApp = true }
                    }
                }
                TextField("标识符", text: $bundleID, prompt: Text("可选，例如 md.obsidian"))
                if appState.config.usesAppPanels {
                    Picker("快捷面板", selection: $profile) {
                        ForEach(PanelContext.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
            if !warning.isEmpty {
                Text(warning).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加", action: add).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 430)
        .fileImporter(isPresented: $choosingApp, allowedContentTypes: [.applicationBundle]) { result in
            do {
                let url = try result.get()
                name = url.deletingPathExtension().lastPathComponent
                bundleID = Bundle(url: url)?.bundleIdentifier ?? ""
                warning = ""
            } catch { warning = error.localizedDescription }
        }
    }

    private func add() {
        let appName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appName.isEmpty else { warning = "请选择应用或输入名称。"; return }
        let duplicate = appState.config.rules.contains {
            $0.name.lowercased() == appName.lowercased()
                || (!identifier.isEmpty && $0.bundleIdentifier?.lowercased() == identifier.lowercased())
        }
        guard !duplicate else { warning = "此应用已有规则。"; return }
        let rule = AppRule(name: appName, bundleIdentifier: identifier.isEmpty ? nil : identifier, profile: profile)
        appState.config.rules.insert(rule, at: 0)
        appState.persistConfig(toast: "已添加「\(appName)」规则")
        onAdded()
        dismiss()
    }
}
