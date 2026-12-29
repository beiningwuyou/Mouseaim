import MacMouseCore
import SwiftUI
import UniformTypeIdentifiers

struct PrivacySettingsView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        Form {
            ClipboardPrivacy(appState: appState, history: appState.clipboardHistory,
                             controls: appState.ai.privacy, archive: appState.archive)
            AIPrivacy(ai: appState.ai, controls: appState.ai.privacy)
            ArchivePrivacy(archive: appState.archive, controls: appState.ai.privacy, autoScan: appState.monitorRuntime)
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
    }
}

private struct ClipboardPrivacy: View {
    @ObservedObject var appState: AppState
    @ObservedObject var history: ClipboardHistory
    @ObservedObject var controls: PrivacyControls
    @ObservedObject var archive: CaptureArchive
    @State private var removal: Set<UUID>?
    @State private var period = ""
    @State private var noItems = false

    private var enabled: Bool { appState.config.preferences.clipboardHistoryEnabled }
    private var active: Bool { enabled && appState.config.preferences.enabled && history.enabled }
    private var summary: String {
        if !enabled { return "历史记录已关闭" }
        if !appState.config.preferences.enabled { return "全部增强已暂停" }
        if !history.enabled { return "未开始记录" }
        if history.needsPermission { return "记录已暂停，请允许读取剪贴板" }
        return "记录中 · 内存中有 \(history.buffer.entries.count) 条"
    }

    var body: some View {
        Section {
            Toggle("启用剪贴板历史", isOn: appState.preference(\.clipboardHistoryEnabled))
            if let date = controls.pausedUntil {
                LabeledContent("暂停记录至 \(date.formatted(date: .omitted, time: .shortened))") {
                    Button("立即恢复", action: controls.resume)
                }
            } else {
                LabeledContent(summary) {
                    ClipboardPauseMenu(privacy: controls).disabled(!active)
                }
            }
            LabeledContent("清除内存记录") {
                Menu("选择时间范围…") {
                    ForEach([5, 15, 60, 1440], id: \.self) { minutes in
                        let name = minutes >= 60 ? "最近 \(minutes / 60) 小时" : "最近 \(minutes) 分钟"
                        Button(name) { review(minutes, name) }
                    }
                    Divider()
                    Button("全部记录") { review(nil, "全部") }
                }.fixedSize().disabled(history.buffer.entries.isEmpty)
            }
            Toggle(isOn: $archive.archiveText) {
                Text("将最近 50 条文字存为 TXT 明文")
                Text("可能随文件夹同步。暂停记录或关闭历史时不会写入。")
            }.disabled(!enabled && !archive.archiveText)
            Exclusions(controls: controls, scope: .clipboard, title: "不记录这些应用的复制内容")
        } header: {
            Text("剪贴板")
        } footer: {
            Text("暂停会保留已有记录，关闭历史或退出会清空。按复制时的前台应用判断来源，后台复制可能无法识别。")
                .foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert("清除\(period)的 \(removal?.count ?? 0) 条记录？",
               isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
               presenting: removal) { ids in
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { history.removeHistory(ids: ids) }
        } message: { _ in
            Text("只清除所选内存记录。系统剪贴板、存档和新复制的内容会保留。")
        }
        .alert("所选时间内没有记录", isPresented: $noItems) { Button("好") {} }
    }

    private func review(_ minutes: Int?, _ label: String) {
        let ids = history.recentIDs(minutes: minutes)
        if ids.isEmpty { noItems = true; return }
        period = label
        removal = ids
    }
}

private struct Exclusions: View {
    @ObservedObject var controls: PrivacyControls
    let scope: PrivacyControls.Scope
    let title: String
    @State private var invalid = false

    var body: some View {
        LabeledContent(title) {
            Button("添加应用…", systemImage: "plus", action: pick)
        }
        .alert("无法识别应用", isPresented: $invalid) { Button("好") {} } message: {
            Text("请选择带有应用标识符的 .app 文件。")
        }
        ForEach(controls.excluded(scope).sorted(), id: \.self) { id in
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
            HStack(spacing: 10) {
                if let url {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 26, height: 26)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(url?.deletingPathExtension().lastPathComponent ?? id).lineLimit(1)
                    if url != nil { Text(id).foregroundStyle(.secondary).font(.callout).lineLimit(1) }
                }.help(id)
                Spacer()
                Button {
                    controls.setExcluded(id, scope: scope, enabled: false)
                } label: {
                    Image(systemName: "minus.circle").frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(.borderless).accessibilityLabel("从排除名单移除 \(id)")
            }
        }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL.applicationDirectory
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        panel.message = title
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else { invalid = true; continue }
            controls.setExcluded(id, scope: scope, enabled: true)
        }
    }
}

private struct AIPrivacy: View {
    @ObservedObject var ai: AIWorkspace
    @ObservedObject var controls: PrivacyControls

    var body: some View {
        Section {
            Exclusions(controls: controls, scope: .selection, title: "禁止 Skill 读取这些应用的选文")
            if ai.organizer.id == AISkill.organizeSelection.id {
                mode(ai.organizer)
            }
            ForEach(ai.settings.skills) { skill in mode(skill) }
            if let note = ai.message { Text(note).foregroundStyle(.red) }
        } header: {
            Text("AI 与选中文本")
        } footer: {
            Text("本机处理也遵守选文排除名单。只有 AI 提示词会发送内容，发送前确认会显示服务、模型和完整提示词。直接执行仅适用于主动触发的选文。命令行工具在本机运行，可能将内容发送到云端。")
                .foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func mode(_ skill: AISkill) -> some View {
        let id = ai.settings.service(for: skill, available: ai.available)
        let point = ai.point(id, for: skill)
        let service = point?.name ?? ai.settings.services.first(where: { $0.id == id })?.name ?? "未选择服务"
        let model = point.map { $0.model.isEmpty ? "默认模型" : $0.model }
        return Picker(selection: Binding(get: { skill.sending }, set: { value in
            ai.update { settings in
                if skill.id == AISkill.organizeSelection.id {
                    settings.organizerSendMode = value
                } else if let index = settings.skills.firstIndex(where: { $0.id == skill.id }) {
                    settings.skills[index].sendMode = value
                }
            }
        })) {
            ForEach(AISkill.SendMode.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
        } label: {
            Text(skill.name).lineLimit(1)
            Text([skill.input.rawValue, service, model].compactMap { $0 }.joined(separator: " · "))
                .lineLimit(2)
        }.disabled(skill.input != .selection)
    }
}

private struct ArchivePrivacy: View {
    struct Preview: Identifiable {
        let id = UUID()
        let root: URL
        let folder: CaptureArchive.Folder
        let items: [ArchiveOwnership.Item]
    }

    @ObservedObject var archive: CaptureArchive
    @ObservedObject var controls: PrivacyControls
    let autoScan: Bool
    @State private var scans: [CaptureArchive.Folder: ArchiveOwnership.Usage] = [:]
    @State private var busy = false
    @State private var refresh = 0
    @State private var preview: Preview?
    @State private var notice: String?

    var body: some View {
        Section {
            LabeledContent("存档位置") {
                Text(archive.root.path).lineLimit(1).truncationMode(.middle).help(archive.root.path)
                    .foregroundStyle(.secondary)
                Button("打开…") { archive.open() }
            }
            ForEach(CaptureArchive.Folder.allCases, id: \.self) { folder in
                row(folder, usage: scans[folder])
            }
            if let notice { Text(notice).foregroundStyle(.secondary) }
        } header: {
            HStack {
                Text("本地存档")
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(scans.isEmpty ? "检查占用" : "刷新", systemImage: "arrow.clockwise") {
                    refresh += 1
                }.buttonStyle(.borderless).disabled(busy)
            }
        } footer: {
            Text("仅统计各文件夹中的普通文件。旧版、已修改或没有归属标记的文件只计入占用。保留期限用于筛选过期文件，确认后才移入废纸篓。文字存档仍有 50 条上限。")
                .foregroundStyle(.secondary).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(busy)
        .task(id: ScanKey(root: archive.root, refresh: refresh)) {
            scans = [:]
            guard autoScan || refresh > 0 else { return }
            busy = true
            let root = archive.root
            let results = await Self.scan(root)
            guard !Task.isCancelled, root == archive.root else { return }
            scans = results
            busy = false
        }
        .sheet(item: $preview) { selection in
            ArchiveReview(selection: selection) { clean(selection) }
        }
    }

    private struct ScanKey: Equatable { let root: URL; let refresh: Int }

    @concurrent private static func scan(_ root: URL) async -> [CaptureArchive.Folder: ArchiveOwnership.Usage] {
        var results: [CaptureArchive.Folder: ArchiveOwnership.Usage] = [:]
        for folder in CaptureArchive.Folder.allCases where !Task.isCancelled {
            results[folder] = ArchiveOwnership.usage(in: root, folder: folder)
        }
        return results
    }

    private func row(_ folder: CaptureArchive.Folder, usage: ArchiveOwnership.Usage?) -> some View {
        let title = folder == .text ? "文字" : folder.rawValue
        let days = controls.days(for: folder)
        let eligible = usage?.eligible ?? []
        let expired = usage?.expired(days: days) ?? []
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).fontWeight(.medium)
                if let usage {
                    if usage.unreadable { Text("无法读取，请检查位置和权限").foregroundStyle(.secondary) }
                    else {
                        Text("\(usage.count) 个文件 · \(fileSize(usage.bytes)) · 可清理 \(eligible.count) 个")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("查看文件…") { archive.open(folder) }.buttonStyle(.borderless)
            }
            HStack {
                Text("保留期限")
                Picker("\(title)保留期限", selection: Binding(get: { days }, set: { controls.setDays($0, for: folder) })) {
                    Text("不限").tag(0)
                    ForEach([1, 7, 30, 90], id: \.self) { Text("\($0) 天").tag($0) }
                }.labelsHidden().fixedSize()
                Spacer()
                Menu("预览清理…") {
                    Button("过期\(title)（\(expired.count)）") {
                        preview = Preview(root: archive.root, folder: folder, items: expired)
                    }.disabled(expired.isEmpty)
                    Button("全部可清理\(title)（\(eligible.count)）") {
                        preview = Preview(root: archive.root, folder: folder, items: eligible)
                    }
                }.fixedSize().disabled(eligible.isEmpty)
                    .accessibilityLabel("预览清理\(title)")
            }
        }.padding(.vertical, 4)
    }

    private func clean(_ selection: Preview) {
        let directory = archive.directory(selection.folder).path
        guard selection.root == archive.root,
              selection.items.allSatisfy({ $0.url.deletingLastPathComponent().path == directory }) else {
            notice = "存档位置已变化，没有清理文件。"
            return
        }
        busy = true
        Task {
            let moved = await Self.move(selection.items)
            let skipped = selection.items.count - moved
            notice = "已移入废纸篓 \(moved) 个文件。" + (skipped == 0 ? "" : "另有 \(skipped) 个文件已变化或无法移动。")
            refresh += 1
        }
    }

    @concurrent private static func move(_ items: [ArchiveOwnership.Item]) async -> Int {
        ArchiveOwnership.moveToTrash(items)
    }
}

private func fileSize(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

private struct ArchiveReview: View {
    let selection: ArchivePrivacy.Preview
    let onConfirm: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("将这些文件移入废纸篓？").font(.title2.weight(.semibold))
            Text("\(selection.items.count) 个文件 · \(fileSize(selection.items.reduce(0) { $0 + $1.bytes }))")
            Text(selection.root.appendingPathComponent(selection.folder.rawValue).path)
                .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
            List(selection.items) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text(item.modified.formatted()).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(fileSize(item.bytes)).foregroundStyle(.secondary)
                }
            }.listStyle(.bordered).privacySensitive()
            Text("已修改、移动或无法验证的文件会跳过。清空废纸篓前仍可恢复。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("移入废纸篓", role: .destructive) { dismiss(); onConfirm() }
            }
        }.padding(20).frame(width: 508, height: 414)
    }
}
