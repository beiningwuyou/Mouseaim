import AppKit
import MacMouseCore
import SwiftUI

@MainActor
final class ClipboardExportController: NSObject, NSWindowDelegate {
    var onCopyFiles: (([URL], URL) -> Void)?
    private(set) var isSaving = false
    private var panel: NSPanel?
    private let notice = QuickToolNotice()

    func show(directory: URL, format: String? = nil) {
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            notice.show("请先完成或取消上一次保存。")
            return
        }
        let pasteboard = NSPasteboard.general
        let generation = pasteboard.changeCount
        guard let content = ClipboardHistory.readContent(from: pasteboard),
              generation == pasteboard.changeCount else {
            notice.show("无法读取剪贴板，请检查粘贴权限或重新复制。敏感和超大内容会跳过。")
            return
        }
        do {
            let selected = try ClipboardExport.resolveFormat(for: content, requested: format)
            if case .files(let urls) = content {
                onCopyFiles?(urls, directory)
                return
            }
            present(content, directory: directory, format: selected)
        } catch {
            notice.show(error.localizedDescription)
        }
    }

    private func present(_ content: ClipboardContent, directory: URL, format: ClipboardExportFormat) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "将剪贴板保存为文件"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.delegate = self
        let view = ClipboardExportView(
            content: content, directory: directory, format: format,
            onCancel: { [weak panel] in panel?.close() },
            onSaved: { [weak self, weak panel] file in
                panel?.close()
                self?.notice.show("已保存「\(file.lastPathComponent)」")
            },
            onSavingChanged: { [weak self, weak panel] saving in
                self?.isSaving = saving
                panel?.standardWindowButton(.closeButton)?.isEnabled = !saving
            }
        )
        let host = NSHostingView(rootView: view)
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        if let bounds = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: bounds.midX - panel.frame.width / 2,
                                         y: bounds.midY - panel.frame.height / 2))
        } else {
            panel.center()
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !isSaving }

    func windowWillClose(_ notification: Notification) {
        panel?.contentView = nil
        panel = nil
    }
}

struct ClipboardExportView: View {
    let content: ClipboardContent
    let directory: URL
    let onCancel: () -> Void
    let onSaved: (URL) -> Void
    let onSavingChanged: (Bool) -> Void
    private let formats: [ClipboardExportFormat]

    @State private var format: ClipboardExportFormat
    @State private var name: String
    @State private var customExtension = ""
    @State private var saving = false
    @State private var errorMessage = ""
    @State private var thumbnail: NSImage?
    @FocusState private var editingName: Bool

    init(content: ClipboardContent, directory: URL, format: ClipboardExportFormat,
         onCancel: @escaping () -> Void, onSaved: @escaping (URL) -> Void,
         onSavingChanged: @escaping (Bool) -> Void = { _ in }) {
        self.content = content
        self.directory = directory
        self.onCancel = onCancel
        self.onSaved = onSaved
        self.onSavingChanged = onSavingChanged
        formats = ClipboardExport.formats(for: content)
        _format = State(initialValue: format)
        let stamp = Date().formatted(.dateTime.year().month(.twoDigits).day(.twoDigits)
            .hour().minute().second().locale(Locale(identifier: "zh_CN")))
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        _name = State(initialValue: "剪贴板 \(stamp)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            preview
                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                .privacySensitive()
            Divider()
            Form {
                HStack(spacing: 6) {
                    TextField("文件名", text: $name)
                        .focused($editingName)
                        .onChange(of: name) { errorMessage = "" }
                    if format == .custom {
                        Text(".").foregroundStyle(.secondary)
                        TextField("扩展名", text: $customExtension, prompt: Text("如 swift"))
                            .labelsHidden().frame(width: 88)
                            .onChange(of: customExtension) { errorMessage = "" }
                    } else {
                        Text(".\(format.rawValue)").foregroundStyle(.secondary)
                    }
                }
                Picker("格式", selection: $format) {
                    ForEach(formats, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .onChange(of: format) { errorMessage = "" }
                LabeledContent("位置") {
                    Label(directory.path, systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary).help(directory.path)
                }
            }
            .formStyle(.columns)
            Text(errorMessage.isEmpty ? hint : errorMessage)
                .font(.callout).foregroundStyle(errorMessage.isEmpty ? Color.secondary : .red)
                .lineLimit(2).frame(maxWidth: .infinity, minHeight: 32, alignment: .topLeading)
            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("取消", action: onCancel).keyboardShortcut(.cancelAction)
                Button("保存", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                              || (format == .custom && customExtension.isEmpty))
            }
        }
        .disabled(saving)
        .padding(22)
        .frame(width: 488)
        .onAppear { editingName = true }
    }

    @ViewBuilder private var preview: some View {
        HStack(spacing: 12) {
            switch content {
            case .text(let text):
                Image(systemName: "doc.text").font(.title).foregroundStyle(.tint)
                Text(verbatim: String(text.prefix(220))).lineLimit(3)
            case let .image(data, _, width, height):
                Group {
                    if let thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFit()
                    } else {
                        Image(systemName: "photo").font(.title).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 64, height: 48)
                .task {
                    if let image = await ClipboardThumbnails.shared.thumbnail(data), !Task.isCancelled {
                        thumbnail = NSImage(cgImage: image, size: .zero)
                    }
                }
                Text("图片 · \(width) × \(height) 像素").monospacedDigit()
            case .files:
                EmptyView()
            }
        }
    }

    private var hint: String {
        switch format {
        case .json: return "保存前会校验 JSON 并整理缩进。"
        case .csv: return "将制表符分隔的表格转换为 CSV，已有的逗号分隔文本按原样保存。"
        case .webloc: return "保存为可用默认浏览器打开的网址快捷方式。"
        case .jpg: return "JPEG 为有损格式，透明区域将填充白色。"
        case .webp:
            if let bytes = ClipboardExport.estimatedWebPBytes(for: content) {
                let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                return "WebP 文件约占 \(size)。当前系统使用无损编码，保留原始尺寸。"
            }
            return "图片按原始尺寸保存。"
        case .png: return "图片按原始尺寸保存。"
        default: return "按 UTF-8 编码保存原文，已有同名文件时会提示改名。"
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        onSavingChanged(true)
        errorMessage = ""
        Task { [content, directory, name, format, customExtension] in
            do {
                let file = try await Task.detached(priority: .userInitiated) {
                    try ClipboardExport.save(content, in: directory, name: name,
                                             format: format, customExtension: customExtension)
                }.value
                onSavingChanged(false)
                onSaved(file)
            } catch {
                saving = false
                onSavingChanged(false)
                errorMessage = error.localizedDescription
            }
        }
    }
}
