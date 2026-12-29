import MacMouseCore
import SwiftUI

/// Remeasure short text only. Long input and output scroll within the visible screen.
@MainActor
enum AIPanelLayout {
    static let width: CGFloat = 420
    static let compactHeight: CGFloat = 132
    static let maximumWidth: CGFloat = 604
    static let maximumHeight: CGFloat = 496
    static let lineSpacing: CGFloat = 3

    static func textHeight(_ value: String, width: CGFloat, maximum: CGFloat, markdown: Bool = false) -> CGFloat {
        let size = NSSize(width: max(1, width - 48), height: .greatestFiniteMagnitude)
        let sample = String(value.prefix(2400))
        let text = markdown ? AIMarkdown.render(sample) : AIMarkdown.plain(sample)
        let bounds = text.boundingRect(with: size, options: [.usesLineFragmentOrigin, .usesFontLeading])
        return min(maximum, max(42, ceil(bounds.height) + 5))
    }

    static func height(input: String, result: String, expanded: Bool, feedback: Bool, width: CGFloat, markdown: Bool = true) -> CGFloat {
        let reading = !result.isEmpty
        let main = textHeight(reading ? result : input, width: width, maximum: 312, markdown: reading && markdown)
        let original = reading && expanded ? 34 + textHeight(input, width: width, maximum: 104) : 0
        let extra: CGFloat = feedback ? 34 : 0
        return min(maximumHeight, max(compactHeight, 90 + main + original + extra))
    }

    /// Measure at a stable reference width so wrapping a line never causes a resize loop.
    /// A short answer remains compact until the original is explicitly expanded.
    static func size(input: String, result: String, expanded: Bool = false, feedback: Bool = false,
                     availableWidth: CGFloat = maximumWidth, markdown: Bool = true) -> NSSize {
        let text = result.isEmpty ? input : result
        var baseline = textHeight(text, width: width, maximum: 320, markdown: !result.isEmpty && markdown)
        if expanded && !result.isEmpty {
            baseline = max(baseline, textHeight(input, width: width, maximum: 320))
        }
        let preferred: CGFloat = baseline < 120 ? width : (baseline < 244 ? 516 : maximumWidth)
        let w = min(preferred, availableWidth)
        return NSSize(width: w, height: height(input: input, result: result, expanded: expanded,
                                              feedback: feedback, width: w, markdown: markdown))
    }

    static func frame(anchor: NSPoint, height: CGFloat, in visible: NSRect, panelWidth: CGFloat = width) -> NSRect {
        PalettePlacement.frame(anchor: anchor, height: height, in: visible, panelWidth: panelWidth)
    }

    static func placement(near point: NSPoint, avoiding selection: NSRect?, size: NSSize,
                          in visible: NSRect, previous: NSRect? = nil) -> NSRect {
        PalettePlacement.placement(near: point, avoiding: selection, size: size, in: visible,
                                   previous: previous, minimumHeight: compactHeight)
    }
}

struct AIPanelView: View {
    @ObservedObject var ai: AIWorkspace
    @ObservedObject var session: AISession
    @State private var focusRequest = 0
    @State private var showOriginal = false
    @State private var width = AIPanelLayout.width
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var local: Bool { session.skill?.isLocal == true }
    private var endpoint: AIPoint? { ai.point(session.serviceID, for: session.skill) }
    private var isEmpty: Bool { session.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var hasResult: Bool { !session.result.isEmpty }
    private var streaming: Bool { session.running && !hasResult && !session.partialResult.isEmpty }
    private var showingOutput: Bool { hasResult || streaming }
    private var expanded: Bool { hasResult && showOriginal }
    private var copied: Bool { hasResult && session.feedback == "已复制" }
    private var note: String? {
        if copied { return nil }
        if let feedback = session.feedback { return feedback }
        guard !showingOutput, let name = session.fileName else { return nil }
        return "文件正文 · \(name)"
    }
    private var preferredSize: NSSize? {
        if session.review != nil { return NSSize(width: 490, height: 358) }
        // Leave the window in place while the answer grows. Fit the formatted result once.
        guard !streaming, !session.readingSelection else { return nil }
        return AIPanelLayout.size(input: session.input, result: session.result, expanded: expanded, feedback: note != nil, markdown: !local)
    }

    var body: some View {
        let size = preferredSize
        Group {
            if let review = session.review {
                sendReview(review)
            } else {
                editor
            }
        }
        .panelSurface(radius: 20)
        .padding(3)
        .background {
            GeometryReader { proxy in
                Color.clear.onChange(of: proxy.size.width, initial: true) { _, newWidth in width = newWidth }
            }
        }
        .task(id: size) {
            guard let size else { return }
            // Let the current layout finish before the AppKit window changes its frame.
            await Task.yield()
            if !Task.isCancelled { ai.fitPanel(to: size, for: session) }
        }
        .onChange(of: session.review) { _, review in
            if review == nil { focusRequest += 1 }
        }
    }

    private func sendReview(_ review: AISession.SendReview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("确认发送", systemImage: "lock.shield").font(.headline)
                Spacer()
                Text(review.skill?.name ?? "直接提问").foregroundStyle(.secondary).lineLimit(1)
            }
            .background { AIWindowDragger { ai.willDragPanel(for: session) } }
            LabeledContent("服务", value: review.endpoint.name).help(review.endpoint.path)
            LabeledContent("模型", value: review.model).lineLimit(2).help(review.model)
            if let name = session.fileName {
                LabeledContent("文件正文", value: name).lineLimit(1).truncationMode(.middle).help(name)
            }
            Text("将通过本机命令行工具发送以下内容。工具可能联网，数据保留取决于服务商。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: review.prompt).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .privacySensitive()
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                if review.skill?.output == .copy { Text("完成后自动复制").foregroundStyle(.secondary) }
                Spacer()
                Button("返回编辑", action: session.cancelReview)
                Button("确认发送", action: session.confirmSend)
                    .buttonStyle(.borderedProminent)
                    .disabled(endpoint != review.endpoint)
            }
        }.padding(16)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .frame(minHeight: 28)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .background { AIWindowDragger { ai.willDragPanel(for: session) } }
            VStack(alignment: .leading, spacing: 8) {
                if !showingOutput || expanded {
                    if expanded {
                        Text(session.fileName.map { "原文 · \($0)" } ?? "原文")
                            .font(.callout.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    inputArea
                        .frame(maxHeight: expanded ? AIPanelLayout.textHeight(session.input, width: width, maximum: 104) : .infinity)
                    if expanded { Divider() }
                }
                if showingOutput {
                    AITextArea(text: .constant(streaming ? session.partialResult : session.result),
                               editable: false, isResult: true, streaming: streaming, markdown: !local,
                               focusRequest: expanded || streaming ? nil : focusRequest)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel(streaming ? "正在生成的内容" : "处理结果")
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            if let note {
                Text(note).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    .help(note).padding(.bottom, 4).padding(.horizontal, 17)
            }
            footer.padding(.horizontal, 10)
        }
        .padding(.bottom, 8)
        .animation(reduceMotion || streaming ? nil : .easeOut(duration: 0.14), value: showingOutput)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: expanded)
        .onChange(of: hasResult) { _, result in
            showOriginal = false
            if !result { focusRequest += 1 }
        }
        .onChange(of: session.running) { _, running in
            if !running { focusRequest += 1 }
        }
        .onChange(of: ai.available) { _, _ in
            if session.serviceID == nil {
                session.serviceID = ai.settings.service(for: session.skill, available: ai.available)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Menu {
                Button("直接提问", systemImage: "bubble.left") { select(nil) }
                if ai.organizer.id == AISkill.organizeSelection.id {
                    Button("整理文段", systemImage: "text.badge.checkmark") { select(ai.organizer) }
                }
                Divider()
                ForEach(ai.settings.skills) { skill in
                    Button(skill.name, systemImage: skill.symbol) { select(skill) }
                }
                if !ai.settings.localSkills.isEmpty {
                    Section("本机处理") {
                        ForEach(ai.settings.localSkills) { skill in
                            Button(skill.name, systemImage: skill.symbol) { select(skill) }
                        }
                    }
                }
            } label: {
                Label(session.skill?.name ?? "直接提问", systemImage: session.skill?.symbol ?? "bubble.left")
                    .font(.headline).lineLimit(1)
            }
            .menuStyle(.borderlessButton)
            .fixedSize(horizontal: (session.skill?.name.count ?? 0) <= 8, vertical: false)
            .frame(maxWidth: width * 0.42, alignment: .leading)
            .disabled(session.running)
            .accessibilityLabel("处理方式，\(session.skill?.name ?? "直接提问")")
            Spacer(minLength: 32)
            if local {
                Button("本机处理", systemImage: "desktopcomputer") { settings(.skills) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).font(.callout)
                    .disabled(session.running).help("仅在本机处理 · 管理 Skill")
            } else {
                serviceMenu
            }
            Button(action: ai.dismiss) {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.hierarchical).font(.title3)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(PaletteButtonStyle()).foregroundStyle(.secondary)
            .accessibilityLabel("关闭面板并丢弃本次内容")
            .help("关闭并丢弃本次内容")
        }
    }

    private var serviceMenu: some View {
        Menu {
            ForEach(ai.available) { item in
                Button(item.name) {
                    guard session.serviceID != item.id else { return }
                    session.serviceID = item.id
                    session.feedback = nil
                    session.result = ""
                }
            }
            Divider()
            Button("管理 AI 服务…") { settings(.aiServices) }
            Button("整理文段与 Skill…") { settings(.skills) }
        } label: {
            Text(endpoint?.name ?? "选择服务").lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: (endpoint?.name.count ?? 0) <= 11, vertical: false)
        .frame(maxWidth: width * 0.30, alignment: .trailing)
        .font(.callout).foregroundStyle(.secondary).disabled(session.running)
        .help(endpoint.flatMap { $0.model.isEmpty ? nil : $0.model } ?? "CLI 默认模型")
    }

    private var inputArea: some View {
        AITextArea(text: Binding(get: { session.input }, set: session.editInput),
                   editable: !session.running, isResult: false, streaming: false,
                   focusRequest: session.running ? nil : focusRequest, inputSession: session)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityLabel("输入文本")
            .overlay(alignment: .topLeading) {
                if session.input.isEmpty && !session.running {
                    Text(session.skill == nil ? "输入问题或拖入文本文件…" : "输入文字或拖入文本文件…")
                        .foregroundStyle(.secondary).padding(.leading, 5).allowsHitTesting(false)
                }
            }
    }

    private var footer: some View {
        HStack(spacing: 9) {
            if session.running {
                ProgressView().controlSize(.small)
                Text(session.importingFile ? "正在读取文件…" : session.readingSelection ? "正在读取选区…" : local ? "正在本机处理…" : streaming ? "正在生成…" : "正在等待 \(endpoint?.name ?? "服务") 回复…")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("停止", systemImage: "stop.fill", action: session.cancel)
            } else if hasResult {
                Button(showOriginal ? "收起原文" : "查看原文",
                       systemImage: showOriginal ? "chevron.up" : "chevron.down") {
                    showOriginal.toggle()
                    focusRequest += 1
                }.buttonStyle(.borderless)
                moreActions
                Spacer(minLength: 0)
                resultActions
            } else {
                if session.input.isEmpty {
                    Button("读取剪贴板", systemImage: "clipboard", action: session.pasteInput)
                        .buttonStyle(.borderless)
                } else { moreActions }
                Spacer(minLength: 0)
                Text(privacy).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .multilineTextAlignment(.trailing).help(privacy)
                if local || endpoint != nil {
                    Button(local ? "处理" : session.skill?.sending == .confirm ? "预览…" : "运行") { session.run(using: endpoint) }
                        .buttonStyle(.borderedProminent).disabled(isEmpty)
                        .help("运行")
                } else {
                    Button("AI 服务…") { settings(.aiServices) }
                }
            }
        }
        .frame(minHeight: 28)
        .padding(.horizontal, 3)
    }

    private var moreActions: some View {
        Menu {
            if let endpoint {
                Button("预览发送内容…", systemImage: "eye") {
                    session.run(using: endpoint, preview: true)
                }.disabled(isEmpty)
            }
            if hasResult {
                Button("重新运行", systemImage: "arrow.clockwise") {
                    session.run(using: endpoint)
                }.disabled((!local && endpoint == nil) || isEmpty)
                Divider()
            }
            Button("用剪贴板替换输入", systemImage: "clipboard", action: session.pasteInput)
            Button("清空输入和结果", systemImage: "xmark.circle") {
                session.editInput("")
                focusRequest += 1
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title3)
                .frame(width: 28, height: 28)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("更多操作").help(hasResult ? "重新运行、读取剪贴板或清空" : "读取剪贴板或清空")
    }

    private var privacy: String {
        if local {
            return session.skill?.output == .copy ? "本机处理，完成后自动复制" : "仅在本机处理"
        }
        guard let endpoint else { return ai.scanning ? "正在检测服务…" : "请选择可用服务" }
        let notice = session.skill?.sending == .confirm ? "确认后发送至 \(endpoint.name)" : "运行时发送至 \(endpoint.name)"
        if session.skill?.output == .copy { return notice + "，完成后自动复制" }
        if session.skill?.output == .replace && session.canReplace { return notice + "，确认后替换" }
        return notice
    }

    private var replaceButton: some View {
        Button("替换原文", systemImage: "arrow.uturn.left", action: ai.replace)
            .help(session.bridge.usesTemporaryPaste
                  ? "临时使用剪贴板粘贴到原选区，不发送消息。期间没有新复制时恢复剪贴板。"
                  : "仅在原选区未改变时替换")
    }

    @ViewBuilder private var resultActions: some View {
        if session.canReplace && session.skill?.output == .replace {
            Button(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc", action: session.copy)
            replaceButton.buttonStyle(.borderedProminent)
        } else {
            if session.canReplace { replaceButton }
            Button(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc", action: session.copy)
                .buttonStyle(.borderedProminent)
        }
    }

    private func select(_ skill: AISkill?) {
        session.prepare(skill, in: ai, preserveInput: true)
        focusRequest += 1
    }

    private func settings(_ section: SettingsSection) {
        if section == .skills { ai.skillCategory = local ? .local : .prompt }
        ai.visitSettings(section, preserving: session)
    }
}

/// The entire title strip is draggable behind its native menus and close button.
private struct AIWindowDragger: NSViewRepresentable {
    var onDrag: () -> Void
    final class Handle: NSView {
        var onDrag: (() -> Void)?
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            onDrag?()
            window?.performDrag(with: event)
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    }

    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ nsView: Handle, context: Context) { nsView.onDrag = onDrag }
}

/// Append literal deltas while the Markdown syntax is incomplete. Format the final
/// response even if its source is byte-for-byte identical to the last preview.
@MainActor
struct AIResultText {
    private var source: String?
    private(set) var streaming = false
    private var markdown = true

    mutating func display(_ text: String, streaming: Bool, markdown: Bool = true, in editor: NSTextView) {
        guard let storage = editor.textStorage else { return }
        // Check the preview before the final formatting changes line heights.
        let readingEarlier = self.streaming && editor.visibleRect.maxY < editor.bounds.maxY - 2
        guard update(text, streaming: streaming, markdown: markdown, in: storage), !readingEarlier else { return }

        let destination = NSRange(location: streaming ? storage.length : 0, length: 0)
        if !streaming { editor.setSelectedRange(destination) }
        editor.scrollRangeToVisible(destination)
    }

    mutating func update(_ text: String, streaming: Bool, markdown: Bool = true, in storage: NSMutableAttributedString) -> Bool {
        if self.markdown == markdown, self.streaming == streaming, source?.utf8.elementsEqual(text.utf8) == true { return false }
        if streaming, self.streaming, let source, text.utf8.starts(with: source.utf8) {
            let delta = String(decoding: text.utf8.dropFirst(source.utf8.count), as: UTF8.self)
            storage.append(AIMarkdown.plain(delta))
        } else {
            storage.setAttributedString(streaming || !markdown ? AIMarkdown.plain(text) : AIMarkdown.render(text))
            self.markdown = markdown
        }
        source = text
        self.streaming = streaming
        return true
    }
}

/// An overlay scroller preserves natural scrolling without painting a permanent
/// rectangular track inside the rounded input, including with external mice.
private struct AITextArea: NSViewRepresentable {
    @Binding var text: String
    let editable: Bool
    let isResult: Bool
    let streaming: Bool
    var markdown = true
    let focusRequest: Int?
    var inputSession: AISession?

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var binding: Binding<String>
        var focusRequest = -1
        var resultText = AIResultText()
        init(_ binding: Binding<String>) { self.binding = binding }
        func textDidChange(_ note: Notification) {
            guard let editor = note.object as? NSTextView, editor.isEditable else { return }
            binding.wrappedValue = editor.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = isResult ? NSTextView.scrollableTextView() : AIInputTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        if let editor = scroll.documentView as? NSTextView {
            editor.identifier = NSUserInterfaceItemIdentifier("MacMouse.AI.Text")
            editor.isRichText = isResult
            if isResult {
                editor.isAutomaticLinkDetectionEnabled = false
                editor.isAutomaticDataDetectionEnabled = false
            }
            editor.drawsBackground = false
            editor.allowsUndo = !isResult
            let style = NSMutableParagraphStyle()
            style.lineSpacing = AIPanelLayout.lineSpacing
            editor.defaultParagraphStyle = style
            editor.font = .preferredFont(forTextStyle: .body)
            editor.textColor = .textColor
            editor.delegate = context.coordinator
            editor.setAccessibilityLabel(isResult ? "处理结果" : "输入文本")
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView else { return }
        (editor as? AIInputTextView)?.session = inputSession
        let coordinator = context.coordinator
        coordinator.binding = $text
        if editor.isEditable != editable { editor.isEditable = editable }
        let selectable = !streaming
        if editor.isSelectable != selectable { editor.isSelectable = selectable }
        if isResult {
            coordinator.resultText.display(text, streaming: streaming, markdown: markdown, in: editor)
        } else if !editor.string.utf8.elementsEqual(text.utf8), !editor.hasMarkedText() {
            editor.undoManager?.removeAllActions(withTarget: editor)
            editor.string = text
            editor.scrollRangeToVisible(NSRange(location: 0, length: 0))
        }
        if let focusRequest, coordinator.focusRequest != focusRequest {
            coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak editor, weak coordinator] in
                guard let editor, coordinator?.focusRequest == focusRequest,
                      let window = editor.window, window.isKeyWindow else { return }
                window.initialFirstResponder = editor
                if window.firstResponder !== editor { window.makeFirstResponder(editor) }
            }
        }
    }
}
