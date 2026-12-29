import AppKit
import MacMouseCore
import SwiftUI
import UniformTypeIdentifiers

private extension AppRule {
    var context: AppExecutionContext { .init(bundleIdentifier: bundleIdentifier, appName: name) }
}

struct AppRulesView: View {
    @ObservedObject var appState: AppState
    @State private var editing: AppRule?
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
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                ActionSearchField(text: $query, prompt: "搜索应用名称或标识符").frame(height: 28)
                Button("添加应用", systemImage: "plus") { editing = AppRule(name: "") }
            }
            if let app = appState.lastExternalApp, !app.isTerminated, let name = app.localizedName {
                let rule = appState.config.resolveRule(bundleIdentifier: app.bundleIdentifier, appName: name)
                let context = AppExecutionContext(bundleIdentifier: app.bundleIdentifier, appName: name)
                HStack(spacing: 10) {
                    AppIcon(bundleID: app.bundleIdentifier)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("最近使用 · \(name)").font(.headline).lineLimit(1)
                        RuleSummary(appState: appState, app: context, rule: rule)
                    }
                    Spacer()
                    Button(rule == nil ? "添加规则…" : "编辑规则…") {
                        editing = rule ?? AppRule(name: name, bundleIdentifier: app.bundleIdentifier)
                    }
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
            }
            List(filteredRules) { rule in
                HStack(spacing: 10) {
                    Button { editing = rule } label: {
                        HStack(spacing: 10) {
                            AppIcon(bundleID: rule.bundleIdentifier)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(rule.name).fontWeight(.medium).lineLimit(1)
                                    if let id = rule.bundleIdentifier {
                                        Text(id).foregroundStyle(.secondary).font(.caption).lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                RuleSummary(appState: appState, app: rule.context, rule: rule)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("编辑\(rule.name)的应用规则")
                    ruleActions(rule)
                }
                .padding(.vertical, 8)
            }
            .listStyle(.inset)
            .clipShape(.rect(cornerRadius: 12))
            .overlay {
                if appState.config.rules.isEmpty {
                    ContentUnavailableView("尚未添加应用", systemImage: "macwindow.badge.plus",
                        description: Text("添加应用后，可单独调整手势、滚动和快捷面板。"))
                } else if filteredRules.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            Text("未指定的项目沿用通用设置。优先按应用标识符匹配，仅填写名称时需与应用名完全一致。")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .sheet(item: $editing) { rule in
            RuleEditor(appState: appState, draft: rule) { query = "" }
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

    private func ruleActions(_ rule: AppRule) -> some View {
        let context = appState.config.resolvedRule(for: rule.context, override: rule).profile
        return HStack(spacing: 12) {
            Button("编辑") { editing = rule }
            Button { appState.presentedLiveRadialContext = context } label: {
                Image(systemName: "play.circle").frame(width: 24, height: 26)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("试用\(rule.name)的快捷面板")
            .help("试用面板，不执行实际操作")
            .disabled(appState.config.panelLayout(for: context).isEmpty)
            Button { removal = rule } label: {
                Image(systemName: "minus.circle").frame(width: 24, height: 26)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("移除\(rule.name)的规则")
            .help("移除此应用的规则")
        }
    }
}

private struct RuleSummary: View {
    @ObservedObject var appState: AppState
    let app: AppExecutionContext
    let rule: AppRule?

    var body: some View {
        Text(summary)
            .font(.callout).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var summary: String {
        let config = appState.config
        let effective = config.resolvedRule(for: app, override: rule)
        guard config.preferences.enabled else { return "全部增强已暂停" }
        guard !appState.mousePaused else { return "鼠标与触控板已暂停" }
        let scroll = effective.scrollEnabled ? "滚动增强开" : "滚动增强关"
        guard effective.gestureEnabled else { return "手势关  ·  " + scroll }
        var parts = ["手势开", scroll]
        if let source = BasketRightClick.Source(app: app.bundleIdentifier) {
            let sources = config.preferences.collectionSources
            let scope: String?
            switch source {
            case .finder:
                if sources.contains(.finder) && sources.contains(.desktop) { scope = "" }
                else if sources.contains(.finder) { scope = "（仅访达）" }
                else if sources.contains(.desktop) { scope = "（仅桌面）" }
                else { scope = nil }
            case .photos: scope = sources.contains(.photos) ? "" : nil
            case .browser: scope = sources.contains(.browser) ? "" : nil
            case .pins: scope = nil
            }
            if let scope, effective.doubleRightClickToCollect { parts.append("双击收集开" + scope) }
            else { parts.append("双击收集关") }
        }
        parts.append(effective.rightHoldCaptureEnabled ? "长按框选开" : "长按框选关")
        parts.append(config.usesAppPanels ? effective.profile.title + "面板" : "共用面板")
        return parts.joined(separator: "  ·  ")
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

struct RuleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var appState: AppState
    @State var draft: AppRule
    var onSaved: () -> Void
    @State private var warning = ""
    @State private var choosingApp = false

    private var existing: Bool { appState.config.rules.contains { $0.id == draft.id } }
    private var others: [AppRule] { appState.config.rules.filter { $0.id != draft.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(existing ? "编辑应用规则" : "添加应用规则").font(.title3.bold())
                Spacer()
                Menu("复制其他规则") {
                    ForEach(others) { rule in
                        let duplicateName = others.contains { $0.id != rule.id && $0.name == rule.name }
                        Button(duplicateName ? rule.name + " · " + (rule.bundleIdentifier ?? "按名称") : rule.name) {
                            draft.copyOverrides(from: rule)
                        }
                    }
                }
                .fixedSize()
                .disabled(others.isEmpty)
            }
            Form {
                Section {
                    HStack {
                        TextField("应用名称", text: $draft.name, prompt: Text("例如 Obsidian"))
                        Button("选择应用…") { choosingApp = true }
                    }
                    TextField("应用标识符", text: Binding(get: { draft.bundleIdentifier ?? "" },
                              set: { draft.bundleIdentifier = $0 }), prompt: Text("可选，例如 md.obsidian"))
                }
                Section {
                    setting("鼠标与触控板手势", $draft.gestureEnabled)
                    setting("滚动增强", $draft.scrollEnabled)
                    setting("双击右键收集", $draft.doubleRightClickToCollect)
                    setting("长按右键框选", $draft.rightHoldCaptureEnabled)
                    if appState.config.usesAppPanels {
                        Picker("快捷面板", selection: $draft.profile) {
                            Text("自动识别").tag(nil as PanelContext?)
                            ForEach(PanelContext.allCases) { Text($0.title).tag(Optional($0)) }
                        }
                    }
                } footer: {
                    Text("关闭手势会停用收集和框选。收集仅适用于中转站中已选的来源。")
                        .foregroundStyle(.secondary).font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .formStyle(.grouped)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("生效设置").font(.callout.weight(.medium)).fixedSize()
                RuleSummary(appState: appState, app: draft.context, rule: draft)
            }
            if !warning.isEmpty { Text(warning).foregroundStyle(.red).font(.callout) }
            HStack {
                Button("全部继承") { draft.copyOverrides(from: nil) }
                Spacer()
                Button("取消") { dismiss() }
                Button(existing ? "保存" : "添加", action: save).buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 496, height: 520)
        .fileImporter(isPresented: $choosingApp, allowedContentTypes: [.applicationBundle]) { result in
            do {
                let url = try result.get()
                draft.name = url.deletingPathExtension().lastPathComponent
                draft.bundleIdentifier = Bundle(url: url)?.bundleIdentifier
                warning = ""
            } catch { warning = error.localizedDescription }
        }
    }

    private func setting(_ label: String, _ selection: Binding<Bool?>) -> some View {
        Picker(label, selection: selection) {
            Text("继承").tag(nil as Bool?)
            Text("开启").tag(Optional(true))
            Text("关闭").tag(Optional(false))
        }
        .pickerStyle(.segmented)
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = draft.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        draft.bundleIdentifier = identifier.isEmpty ? nil : identifier
        guard !draft.name.isEmpty else { warning = "请选择应用或输入名称。"; return }
        let duplicate = others.contains {
            if !identifier.isEmpty { return $0.bundleIdentifier?.lowercased() == identifier.lowercased() }
            return ($0.bundleIdentifier ?? "").isEmpty && $0.name.lowercased() == draft.name.lowercased()
        }
        guard !duplicate else { warning = "此应用已有规则。"; return }
        if let index = appState.config.rules.firstIndex(where: { $0.id == draft.id }) {
            appState.config.rules[index] = draft
        } else {
            appState.config.rules.insert(draft, at: 0)
        }
        appState.persistConfig(toast: "已保存「\(draft.name)」规则")
        onSaved()
        dismiss()
    }
}
