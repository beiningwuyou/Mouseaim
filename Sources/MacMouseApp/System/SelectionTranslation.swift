import AppKit
import NaturalLanguage
import SwiftUI
import Translation

@MainActor
final class SelectionTranslation {
    var onOpenAI: ((String, String?, NSPoint) -> Void)?
    private var panel: TranslationPanel?
    var isPresented: Bool { panel?.isVisible == true }

    func show(_ text: String, at location: NSPoint) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) ?? NSScreen.main
        else { return }
        dismiss()
        let layout = TranslationLayout(text: text)
        let frame = PalettePlacement.placement(near: location, avoiding: nil, size: layout.size,
                                               in: screen.visibleFrame, minimumHeight: layout.size.height)
        let window = TranslationPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                                      backing: .buffered, defer: false)
        window.owner = self
        window.title = "选区翻译"
        window.identifier = NSUserInterfaceItemIdentifier("MacMouse.Translation")
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isRestorable = false
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.hasShadow = true
        window.isFloatingPanel = true
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: SelectionTranslationView(
            text: text,
            openAI: onOpenAI.map { action in
                { [weak self, weak window] target in
                    guard let self, let window, self.panel === window else { return }
                    self.dismiss()
                    action(text, target, location)
                }
            },
            close: { [weak self, weak window] in
                guard let window, self?.panel === window else { return }
                self?.dismiss()
            }
        ))
        host.sizingOptions = []
        window.contentView = host
        window.setFrame(frame, display: false)
        panel = window
        window.presentPalette(takingFocus: true)
    }

    func dismiss() {
        panel?.owner = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
}

private final class TranslationPanel: NSPanel {
    weak var owner: SelectionTranslation?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performClose(_ sender: Any?) { owner?.dismiss() }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            owner?.dismiss()
            return
        }
        super.sendEvent(event)
    }
}

struct TranslationPair: Hashable {
    var source: String
    var target: String

    init(text: String) {
        let sample = String(text.prefix(2048)).trimmingCharacters(in: .whitespacesAndNewlines)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        let language = recognizer.dominantLanguage
        source = language.map { Self.code(Locale.Language(identifier: $0.rawValue)) } ?? ""
        // Very short identifiers such as "CLI" and "AppKit" are often classified
        // as Turkish. Shared Han characters can likewise be assigned to zh-TW.
        // Keep explicit picker changes exact and only disambiguate automatic input.
        let candidates = recognizer.languageHypotheses(withMaximum: 4)
        if source == "zh-Hant", sample.applyingTransform(.init("Traditional-Simplified"), reverse: false) == sample {
            source = "zh-Hans"
        } else if sample.utf8.count <= 48, sample.utf8.allSatisfy({ $0 < 128 }),
                  sample.contains(where: { $0.isLetter }),
                  (candidates.values.max() ?? 0) < 0.60,
                  (candidates[.english] != nil || sample.contains(where: { $0.isUppercase })) {
            source = "en"
        }
        target = source.hasPrefix("zh") ? "en" : "zh-Hans"
    }

    static func code(_ language: Locale.Language) -> String {
        if language.languageCode?.identifier == "zh" {
            return language.script?.identifier == "Hant" ? "zh-Hant" : "zh-Hans"
        }
        return language.minimalIdentifier
    }
}

struct TranslationLayout {
    let size: CGSize
    let excerptHeight: CGFloat

    init(text: String) {
        // A bounded measurement covers short phrases and explicit line breaks.
        // Leave room for the offline language controls even for one-word queries.
        let short = text.utf8.count < 160
        let width: CGFloat = short ? 420 : 460
        let measured = (String(text.prefix(1200)) as NSString).boundingRect(
            with: CGSize(width: width - 50, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 15)])
        excerptHeight = min(82, max(26, ceil(measured.height * 1.2) + 2))
        size = CGSize(width: width, height: 184 + excerptHeight + (short ? 0 : 52))
    }
}

struct SelectionTranslationView: View {
    let text: String
    private let layout: TranslationLayout
    let preview: String?
    let openAI: ((String?) -> Void)?
    let close: () -> Void
    @State private var pair: TranslationPair
    @State private var languages = ["zh-Hans", "zh-Hant", "en", "ja", "ko", "fr", "de", "es"]
    @State private var systemTranslation = false

    init(text: String, preview: String? = nil, openAI: ((String?) -> Void)? = nil, close: @escaping () -> Void = {}) {
        self.text = text
        self.layout = TranslationLayout(text: text)
        self.preview = preview
        self.openAI = openAI
        self.close = close
        _pair = State(initialValue: TranslationPair(text: text))
    }

    @available(macOS 15, *)
    private nonisolated static func availableLanguages() async -> [String] {
        await LanguageAvailability().supportedLanguages.map(TranslationPair.code)
    }

    private static func name(_ id: String) -> String {
        switch id {
        case "": "选择语言"
        case "zh-Hans": "简体中文"
        case "zh-Hant": "繁体中文"
        case "en": "英语"
        default: Locale(identifier: "zh-Hans").localizedString(forIdentifier: id) ?? id
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if #available(macOS 15, *) {
                    languagePicker("原文语言", selection: $pair.source)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    languagePicker("译文语言", selection: $pair.target)
                } else {
                    Label("选区翻译", systemImage: "character.bubble").font(.headline)
                }
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.title3).symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("关闭翻译").help("关闭翻译 (Esc)")
            }
            TranslationText(value: text).foregroundStyle(.secondary).frame(height: layout.excerptHeight)
            Divider()
            if let preview {
                TranslationOutput(value: preview)
            } else if #available(macOS 15, *) {
                NativeTranslation(text: text, pair: pair, openAI: openAI.map { action in { action(Self.name(pair.target)) } }).id(pair)
            } else {
                Spacer()
                if #available(macOS 14.4, *) {
                    Button("使用系统翻译…") { systemTranslation = true }
                        .translationPresentation(isPresented: $systemTranslation, text: text)
                } else {
                    Text("系统翻译需要 macOS 14.4 或更高版本。")
                }
                if let openAI { Button("在 AI 面板翻译…") { openAI(nil) } }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .panelSurface(radius: 19)
        .padding(3)
        .task {
            guard preview == nil, #available(macOS 15, *) else { return }
            let codes = await Self.availableLanguages()
            if !Task.isCancelled && !codes.isEmpty { languages = codes }
        }
    }

    private func languagePicker(_ title: String, selection: Binding<String>) -> some View {
        let choices = Set(languages + [selection.wrappedValue]).sorted { Self.name($0) < Self.name($1) }
        return Picker(title, selection: selection) {
            ForEach(choices, id: \.self) { id in Text(Self.name(id)).tag(id) }
        }
        .labelsHidden().pickerStyle(.menu).frame(maxWidth: 150)
    }
}

private struct TranslationText: View {
    let value: String
    var body: some View {
        ScrollView {
            Text(verbatim: value)
                .font(.system(size: 15)).lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct TranslationOutput: View {
    let value: String
    @State private var copyTitle = "复制译文"

    var body: some View {
        TranslationText(value: value)
        HStack {
            Text("Apple 翻译").foregroundStyle(.secondary).font(.callout)
            Spacer()
            Button {
                let board = NSPasteboard.general
                board.clearContents()
                copyTitle = board.setString(value, forType: .string) ? "已复制" : "复制失败，重试"
            } label: {
                Label(copyTitle, systemImage: copyTitle == "已复制" ? "checkmark" : "doc.on.doc")
            }.buttonStyle(.borderedProminent)
        }
    }
}

@available(macOS 15, *)
private struct NativeTranslation: View {
    let text: String
    let pair: TranslationPair
    let openAI: (() -> Void)?
    @State private var phase: Phase = .working("正在检查语言…")
    @State private var configuration: TranslationSession.Configuration?
    @State private var systemTranslation = false
    @State private var allowDownload = false

    private enum Phase: Sendable {
        case working(String)
        case needsLanguages
        case unavailable(String)
        case result(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch phase {
            case .working(let status):
                HStack {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundStyle(.secondary)
                }
            case .result(let result):
                TranslationOutput(value: result)
            case .needsLanguages:
                Text("当前语言组合暂不可离线使用。可切换上方语言，或直接用系统翻译。")
                HStack {
                    fallbackButtons
                    Button("下载语言…") { start(download: true) }
                }
                .controlSize(.small)
            case .unavailable(let reason):
                Text(reason).foregroundStyle(.secondary)
                HStack { fallbackButtons }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            guard !pair.source.isEmpty else {
                phase = .unavailable("未能识别原文，请选择原文语言。")
                return
            }
            guard pair.source != pair.target else {
                phase = .unavailable("请选择不同的原文和译文语言。")
                return
            }
            let result = await Self.resolve(text, pair: pair)
            guard !Task.isCancelled else { return }
            if let result { phase = result }
            else { start(download: false) }
        }
        .translationTask(configuration, action: Self.translate(text, download: allowDownload) { phase = $0 })
    }

    @ViewBuilder private var fallbackButtons: some View {
        Button("系统翻译…") { systemTranslation = true }
            .translationPresentation(isPresented: $systemTranslation, text: text)
        if let openAI { Button("在 AI 面板翻译…", action: openAI) }
    }

    /// Starting with macOS 26, an installed-only session cannot trigger the
    /// download prompt. Check both available strategies before offering a download.
    private nonisolated static func resolve(_ text: String, pair: TranslationPair) async -> Phase? {
        let source = Locale.Language(identifier: pair.source)
        let target = Locale.Language(identifier: pair.target)
        let status = await LanguageAvailability().status(from: source, to: target)
        guard !Task.isCancelled else { return nil }
        if #available(macOS 26, *) {
            if status == .installed {
                let session = TranslationSession(installedSource: source, target: target)
                if let response = try? await session.translate(text) { return .result(response.targetText) }
            }
            if #available(macOS 26.4, *) {
                var foundInstalledPair = false
                for strategy in [TranslationSession.Strategy.lowLatency, .highFidelity] {
                    let availability = LanguageAvailability(preferredStrategy: strategy)
                    guard !Task.isCancelled, await availability.status(from: source, to: target) == .installed else { continue }
                    foundInstalledPair = true
                    let session = TranslationSession(installedSource: source, target: target, preferredStrategy: strategy)
                    if let response = try? await session.translate(text) { return .result(response.targetText) }
                }
                if foundInstalledPair { return .unavailable("本机语言已安装，翻译服务暂不可用。") }
            }
        }
        switch status {
        case .installed:
            if #available(macOS 26, *) { return .unavailable("本机语言已安装，翻译服务暂不可用。") }
            return nil
        case .supported: return .needsLanguages
        case .unsupported: return .unavailable("系统暂不支持这组语言，请切换语言。")
        @unknown default: return .unavailable("无法检查语言，请稍后重试。")
        }
    }

    // Keep the non-Sendable session in the translation task. Only pass results
    // back to the main actor, and discard responses from a previous language pair.
    private nonisolated static func translate(
        _ text: String, download: Bool, report: @escaping @MainActor (Phase) -> Void
    ) -> (TranslationSession) async -> Void {
        { session in
            do {
                try Task.checkCancellation()
                if download { try await session.prepareTranslation() }
                try Task.checkCancellation()
                let response = try await session.translate(text)
                guard !Task.isCancelled else { return }
                await report(.result(response.targetText))
            } catch {
                guard !Task.isCancelled else { return }
                await report(.unavailable("翻译未完成，请检查语言或稍后重试。"))
            }
        }
    }

    private func start(download: Bool) {
        allowDownload = download
        phase = .working(download ? "正在准备语言…" : "正在翻译…")
        var next = TranslationSession.Configuration(source: Locale.Language(identifier: pair.source),
                                                    target: Locale.Language(identifier: pair.target))
        if let configuration {
            next = configuration
            next.invalidate()
        }
        configuration = next
    }
}
