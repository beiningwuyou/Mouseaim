import MacMouseCore
import SwiftUI

@MainActor
final class AIWorkspace: ObservableObject {
    @Published private(set) var settings = AISettings()
    @Published private(set) var points: [AIPoint] = []
    @Published private(set) var catalog = AIModelCatalog()
    @Published private(set) var otherTools: [String] = []
    @Published private(set) var scanning = false
    @Published private(set) var message: String?
    @Published private(set) var checkResults: [String: String] = [:]
    @Published private(set) var checking: String?
    var openSettings: ((SettingsSection) -> Void)?
    private let store: AISettingsStore
    private let preferences: UserDefaults?
    let live: Bool
    fileprivate let codexOrganizer = CodexOrganizer()
    private static let fastOrganizerKey = "ai.organizerFastCodex"
    @Published var fastOrganizer: Bool {
        didSet {
            preferences?.set(fastOrganizer, forKey: Self.fastOrganizerKey)
            prepareOrganizer()
        }
    }
    private var canSave = true
    private var scanTask: Task<Void, Never>?
    private var checkTask: Task<Void, Never>?
    private var panel: AIFloatingPanel?
    private var session: AISession?
    private var standby: (window: AIFloatingPanel, session: AISession)?
    private var staging: Task<Void, Never>?
    @Published private(set) var suspendedSession: AISession?

    init(directory: URL, live: Bool, preferences: UserDefaults? = nil) {
        self.live = live
        self.preferences = preferences
        fastOrganizer = preferences?.bool(forKey: Self.fastOrganizerKey) ?? false
        store = AISettingsStore(directory: directory)
        do { settings = try store.load() }
        catch {
            message = "无法读取 ai.json。已保留原文件，本次打开期间不能保存修改。"
            canSave = false
        }
        if live { refresh() }
    }

    var available: [AIPoint] { points.filter { !settings.disabled.contains($0.id) } }
    func point(_ id: String?, for skill: AISkill? = nil) -> AIPoint? {
        guard let point = available.first(where: { $0.id == id }) else { return nil }
        return catalog.configured(point, settings: settings, for: skill)
    }

    @discardableResult func update(_ change: (inout AISettings) -> Void) -> Bool {
        guard canSave else { return false }
        var next = settings
        change(&next)
        do {
            try store.save(next)
            if next.disabled != settings.disabled || next.paths != settings.paths || next.models != settings.models || next.efforts != settings.efforts {
                stopCheck()
                session?.cancel()
                checkResults = [:]
            }
            let previous = settings
            settings = next
            if previous.paths["codex"] != next.paths["codex"] {
                codexOrganizer.stop()
            } else { prepareOrganizer() }
            if let suspendedSession, let skill = suspendedSession.skill, previous.skills.contains(skill) {
                let edited = next.skills.first { $0.id == skill.id }
                if edited != skill { suspendedSession.prepare(edited, in: self, preserveInput: true) }
            }
            message = nil
            return true
        } catch {
            message = "设置未保存。请检查名称、提示词、模型和文件权限。"
            return false
        }
    }

    func refresh() {
        guard !scanning else { return }
        scanning = true
        let paths = settings.paths
        let disabled = settings.disabled
        scanTask = Task { [weak self] in
            async let metadata = AIModelCatalog.load()
            async let candidates = AIDiscovery.otherTools()
            var found = await AIDiscovery.discover(excluding: disabled.union(paths.keys))
            for (id, path) in paths where !disabled.contains(id) {
                if let manual = try? await AIDiscovery.inspect(path: path, id: id) {
                    found.append(manual)
                }
            }
            let (catalog, tools) = await (metadata, candidates)
            guard let self, !Task.isCancelled else { return }
            self.catalog = catalog
            self.otherTools = tools.filter { !paths.values.contains($0) }
            self.points = self.settings.services.compactMap { supported in found.first { $0.id == supported.id } }
            self.scanning = false
            self.prepareOrganizer()
            self.checkResults = [:]
            // Pin the first selection. A missing binary must not cause a handoff to another service.
            if self.settings.defaultService == nil, let id = self.available.first(where: { !AIPoint.isCustom($0.id) })?.id {
                self.update { $0.defaultService = id }
            }
        }
    }

    func setService(_ id: String, path: String, model: String, effort: String = "", enabled: Bool, makeDefault: Bool) async throws {
        guard !scanning, !AIPoint.isCustom(id) || !path.isEmpty else { throw CocoaError(.fileReadUnknown) }
        if enabled && !path.isEmpty { _ = try await AIDiscovery.inspect(path: path, id: id) }
        try Task.checkCancellation()
        guard update({ new in
            new.models[id] = model.isEmpty ? nil : model
            new.setEffort(effort, for: id)
            new.paths[id] = path.isEmpty ? nil : path
            if enabled { new.disabled.remove(id) } else { new.disabled.insert(id) }
            if makeDefault && enabled { new.defaultService = id }
        }) else { throw CocoaError(.fileWriteUnknown) }
        points.removeAll { $0.id == id }
        refresh()
    }

    func removeCustomService(_ id: String) {
        guard AIPoint.isCustom(id), !scanning else { return }
        guard settings.defaultService != id, !settings.skills.contains(where: { $0.serviceID == id }) else {
            message = "请先更改引用此工具的默认服务或 Skill。"
            return
        }
        if update({ settings in
            settings.disabled.remove(id)
            settings.paths[id] = nil
            settings.models[id] = nil
            settings.setEffort("", for: id)
        }) {
            points.removeAll { $0.id == id }
            refresh()
        }
    }

    func requestModels(_ point: AIPoint) async throws {
        let models = try await AIDiscovery.listModels(point)
        try Task.checkCancellation()
        catalog.choices[point.id] = models
    }

    func check(_ id: String) {
        guard checking == nil, let endpoint = point(id) else { return }
        checking = id
        checkResults[id] = nil
        checkTask = Task { [weak self] in
            do {
                let reply = try await AIEngine.generate("只回复 OK", using: endpoint)
                try Task.checkCancellation()
                self?.checkResults[id] = reply.trimmingCharacters(in: .whitespacesAndNewlines) == "OK"
                    ? "已验证，可正常回复" : "已收到回复，内容与预期不符"
            } catch {
                guard !Task.isCancelled else { return }
                self?.checkResults[id] = error.localizedDescription
            }
            self?.checking = nil
        }
    }

    func stopCheck() {
        checkTask?.cancel()
        checkTask = nil
        checking = nil
    }

    // Only an explicit trip to Settings keeps a draft. Closing the panel
    // or quitting discards the session, including its input and result.
    func visitSettings(_ section: SettingsSection, preserving current: AISession) {
        guard let openSettings, !current.running else { return }
        current.detachSelection()
        dismiss()
        if !current.input.isEmpty { suspendedSession = current }
        openSettings(section)
    }

    func sessionForPanel(skill: AISkill?) -> AISession {
        if let retained = suspendedSession {
            suspendedSession = nil
            if let skill { retained.prepare(skill, in: self, preserveInput: true) }
            if retained.serviceID == nil {
                retained.serviceID = settings.service(for: retained.skill, available: available)
            }
            retained.feedback = "已保留输入，请确认服务后再运行。"
            return retained
        }
        let fresh = AISession()
        fresh.prepare(skill ?? settings.preferredSkill, in: self)
        return fresh
    }

    var quickSkills: [AISkill] { settings.quickSkills }

    func runQuickSkill(_ id: UUID, at location: NSPoint = NSEvent.mouseLocation) {
        guard let skill = quickSkills.first(where: { $0.id == id }) else { return }
        runQuick(skill, at: location)
    }

    var organizer: AISkill {
        var skill = settings.organizeSelection
        // Pin the chosen CLI even when unavailable. Never forward a selection to a fallback.
        if fastOrganizer, skill.id == AISkill.organizeSelection.id { skill.serviceID = "codex" }
        return skill
    }

    func prepareOrganizer() {
        guard live else { return }
        let skill = organizer
        let builtIn = skill.id == AISkill.organizeSelection.id
        codexOrganizer.warm(fastOrganizer && builtIn ? point("codex", for: skill) : nil)
        let service = settings.service(for: skill, available: available)
        if let standby, standby.session.skill == skill, standby.session.serviceID == service { return }
        discardStandby()
        guard builtIn, point(service, for: skill) != nil else { return }
        // This can be called by the wheel's event tap. Never lay out SwiftUI inside the tap.
        staging = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled, self.standby == nil else { return }
            let shell = self.makeStandby(skill)
            self.standby = shell
            shell.window.contentView?.layoutSubtreeIfNeeded()
            shell.window.displayIfNeeded()
            self.staging = nil
        }
    }

    private func makeStandby(_ skill: AISkill) -> (window: AIFloatingPanel, session: AISession) {
        let fresh = AISession()
        fresh.stageOrganizer(skill, in: self)
        let frame = NSRect(x: 0, y: 0, width: AIPanelLayout.width, height: AIPanelLayout.compactHeight)
        return (makePanel(for: fresh, frame: frame), fresh)
    }

    private func discardStandby() {
        staging?.cancel()
        staging = nil
        standby?.window.contentView = nil
        standby = nil
    }

    func organizeSelection(at location: NSPoint = NSEvent.mouseLocation) {
        let skill = organizer
        let service = settings.service(for: skill, available: available)
        guard skill.id == AISkill.organizeSelection.id, suspendedSession == nil,
              session?.running != true, session?.hasDraft != true,
              let endpoint = point(service, for: skill),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) ?? NSScreen.main,
              let front = NSWorkspace.shared.frontmostApplication else {
            runQuick(skill, at: location)
            return
        }

        if standby?.session.skill != skill || standby?.session.serviceID != service { discardStandby() }
        let (window, fresh) = standby ?? makeStandby(skill)
        standby = nil
        dismiss()
        panel = window
        session = fresh
        window.invocationPoint = location
        let frame = AIPanelLayout.placement(near: location, avoiding: nil,
                                            size: window.frame.size, in: screen.visibleFrame)
        window.setFrame(frame, display: false)
        // Start the off-main selection query alongside presentation. Don't move
        // keyboard focus away from the source editor until the read has finished.
        fresh.readSelection(from: front) { [weak self, weak fresh, weak window] in
            guard let self, let fresh, let window, self.session === fresh, self.panel === window else { return }
            guard NSWorkspace.shared.frontmostApplication?.isEqual(front) == true else {
                self.dismiss()
                return
            }
            if fresh.input.isEmpty {
                fresh.feedback = "没有读到选中文本。可重新选择，或粘贴后运行。"
            } else if self.organizer == skill, self.point(fresh.serviceID, for: skill) == endpoint {
                fresh.run(using: endpoint)
            } else {
                fresh.feedback = "服务或整理方式已变更，请确认后运行。"
            }
            Task { @MainActor [weak self, weak window] in
                await Task.yield()
                guard let window, self?.panel === window, window.isVisible,
                      NSWorkspace.shared.frontmostApplication?.isEqual(front) == true else { return }
                window.makeKey()
                window.focusText()
            }
        }
        window.orderFrontRegardless()
    }

    private func runQuick(_ skill: AISkill, at location: NSPoint) {
        // Only a fresh, deliberate selection can be submitted on invocation.
        // A retained draft, clipboard or manual input always waits for review.
        guard suspendedSession == nil, session?.running != true, session?.hasDraft != true else {
            show(at: location)
            if session?.running != true { session?.feedback = "已保留草稿。关闭面板后可重新处理选区。" }
            return
        }
        let old = session
        show(skill: skill, at: location)
        guard let session, old !== session, skill.input == .selection else { return }
        guard let endpoint = point(session.serviceID, for: session.skill) else { return }
        if !session.input.isEmpty {
            session.run(using: endpoint)
            return
        }
        session.feedback = "没有读到选中文本。可重新选择，或粘贴后运行。"
    }

    /// Opening this preview never reads the clipboard, replaces a selection or starts a CLI.
    func showTranslation(_ text: String, target: String? = nil, at location: NSPoint) {
        if suspendedSession != nil || session?.running == true || session?.hasDraft == true {
            show(at: location)
            session?.feedback = "已保留当前内容。关闭面板后可重新导入识别文字。"
            return
        }
        let skill = AISkill.translation(target: target)
        show(skill: skill, at: location)
        session?.input = text
        session?.feedback = "点「运行」后才会发送给所选服务。"
    }

    func show(skill: AISkill? = nil, at location: NSPoint = NSEvent.mouseLocation) {
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.frame.contains(location) })
                ?? screens.first(where: { $0.frame.insetBy(dx: -0.5, dy: -0.5).contains(location) })
                ?? NSScreen.main else { return }
        // A second invocation on another selection starts fresh. Don't interrupt
        // an active request or discard a draft typed into the existing panel.
        if let panel, let session, session.running || session.hasDraft {
            if !session.running {
                if let skill { session.prepare(skill, in: self, preserveInput: true) }
                session.feedback = "已保留输入。关闭面板后可重新读取选区。"
            }
            if !panel.isVisible || panel.screen != screen {
                panel.invocationPoint = location
                panel.setFrame(AIPanelLayout.placement(near: location, avoiding: session.bridge.selectionBounds,
                                                       size: panel.frame.size, in: screen.visibleFrame), display: true)
            }
            panel.makeKeyAndOrderFront(nil)
            panel.focusText()
            return
        }
        let session = sessionForPanel(skill: skill)
        dismiss()
        self.session = session
        let size = AIPanelLayout.size(input: session.input, result: session.result, feedback: session.feedback != nil,
                                      availableWidth: screen.visibleFrame.width - 24)
        let frame = AIPanelLayout.placement(near: location, avoiding: session.bridge.selectionBounds,
                                            size: size, in: screen.visibleFrame)
        let window = makePanel(for: session, frame: frame)
        window.invocationPoint = location
        panel = window
        window.presentPalette(takingFocus: true)
        window.focusText()
    }

    private func makePanel(for session: AISession, frame: NSRect) -> AIFloatingPanel {
        let window = AIFloatingPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        window.workspace = self
        window.animationBehavior = .none
        window.becomesKeyOnlyIfNeeded = false
        window.title = "AI 浮动面板"
        window.identifier = NSUserInterfaceItemIdentifier("MacMouse.AI")
        window.setAccessibilityIdentifier("MacMouse.AI")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isFloatingPanel = true
        window.isMovable = true
        window.isMovableByWindowBackground = false
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: AIPanelView(ai: self, session: session))
        host.sizingOptions = []
        window.contentView = host
        window.setFrame(frame, display: false)
        return window
    }

    func willDragPanel(for current: AISession) {
        if session === current { panel?.invocationPoint = nil }
    }

    func fitPanel(to size: NSSize, for current: AISession) {
        guard session === current, let panel, let screen = panel.screen else { return }
        let frame: NSRect
        if let point = panel.invocationPoint {
            frame = AIPanelLayout.placement(near: point, avoiding: current.bridge.selectionBounds,
                                            size: size, in: screen.visibleFrame, previous: panel.frame)
        } else {
            // After dragging, the user's chosen position takes precedence.
            let anchor = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
            frame = AIPanelLayout.frame(anchor: anchor, height: size.height, in: screen.visibleFrame,
                                        panelWidth: size.width)
        }
        guard panel.frame != frame else { return }
        panel.setFrame(frame, display: true)
    }

    fileprivate func submit() {
        guard let session, let endpoint = point(session.serviceID, for: session.skill) else { return }
        session.run(using: endpoint)
    }

    func replace() {
        guard let session, let panel, session.canReplace, !session.result.isEmpty else { return }
        panel.orderOut(nil)
        do {
            try session.bridge.replaceSelection(with: session.result)
            dismiss()
        } catch {
            session.canReplace = false
            session.feedback = error.localizedDescription
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func dismiss() {
        suspendedSession = nil
        session?.cancel()
        session?.bridge.reset()
        session = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }
    func shutdown() {
        discardStandby()
        dismiss()
        stopCheck()
        scanTask?.cancel()
        codexOrganizer.stop()
    }
}

@MainActor
final class AISession: ObservableObject {
    @Published var skill: AISkill?
    @Published var serviceID: String?
    @Published var input = ""
    @Published var result = ""
    @Published private(set) var partialResult = ""
    @Published var canReplace = false
    @Published var feedback: String?
    @Published private(set) var running = false
    let bridge: AITextBridge
    private var job: Task<Void, Never>?
    private weak var workspace: AIWorkspace?
    private var source: AISkill.Input = .manual
    var hasDraft: Bool { source == .manual && !input.isEmpty && result.isEmpty }
    var readingSelection: Bool { running && input.isEmpty }

    init(bridge: AITextBridge = AITextBridge()) {
        self.bridge = bridge
    }

    func detachSelection() {
        bridge.reset()
        canReplace = false
        source = .manual
    }

    func editInput(_ text: String) {
        guard !running, !input.utf8.elementsEqual(text.utf8) else { return }
        detachSelection()
        input = text
        result = ""
        feedback = nil
    }

    // Only used with a newly allocated, hidden panel. Do not call prepare() here:
    // it may read another application's selection or the pasteboard.
    func stageOrganizer(_ next: AISkill, in ai: AIWorkspace) {
        workspace = ai
        skill = next
        serviceID = ai.settings.service(for: next, available: ai.available)
        running = true
    }

    // Enter the async read/request before AppKit's next layout pass where supported.
    private func startInteractive(_ work: @escaping @MainActor @Sendable () async -> Void) -> Task<Void, Never> {
        if #available(macOS 26, *) { return Task.immediate(priority: .userInitiated, operation: work) }
        return Task(priority: .userInitiated, operation: work)
    }

    func readSelection(from front: NSRunningApplication, completion: @escaping @MainActor () -> Void) {
        guard readingSelection, job == nil else { return }
        job = startInteractive { [weak self] in
            guard let self else { return }
            let text = await bridge.captureSelection(for: front)
            guard !Task.isCancelled, readingSelection else { return }
            if let text {
                source = .selection
                input = text
                canReplace = bridge.canReplace
            }
            job = nil
            running = false
            completion()
        }
    }

    func prepare(_ next: AISkill?, in ai: AIWorkspace, preserveInput: Bool = false) {
        guard !running else { return }
        workspace = ai
        let keep = preserveInput && !input.isEmpty
        if keep && next == skill { return }
        skill = next
        serviceID = ai.settings.service(for: next, available: ai.available)
        result = ""
        feedback = nil
        let newSource = next?.input ?? .manual
        if keep {
            // A different input rule must not overwrite a draft or bind its
            // result to a newly focused app's selection.
            if newSource != source {
                detachSelection()
                feedback = "已保留当前输入。"
            }
            return
        }
        detachSelection()
        input = ""
        switch newSource {
        case .selection:
            if let text = bridge.captureSelection() {
                source = .selection
                input = text
                canReplace = bridge.canReplace
            }
        case .clipboard: readClipboard()
        case .manual: break
        }
    }

    func readClipboard() {
        guard !running else { return }
        do {
            let text = try bridge.readClipboardText()
            source = .clipboard
            canReplace = false
            result = ""
            input = text
            feedback = nil
        } catch {
            feedback = error.localizedDescription
        }
    }

    func run(using point: AIPoint) {
        guard !running, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let prompt = skill == nil ? input : skill?.prompt(with: input)
        guard input.utf8.count <= 65536, let prompt else {
            feedback = "文本过长，请缩短输入或减少提示词里的占位符。"
            return
        }
        let stamp = skill?.output == .copy ? NSPasteboard.general.changeCount : nil
        let fast = point.id == "codex" && skill?.id == AISkill.organizeSelection.id &&
            skill?.serviceID == "codex" && workspace?.fastOrganizer == true
        let organizer = fast ? workspace?.codexOrganizer : nil
        running = true
        feedback = nil
        result = ""
        partialResult = ""
        job = startInteractive { [weak self] in
            do {
                let answer: String
                if let organizer {
                    answer = try await organizer.generate(prompt, using: point) { [weak self] text in
                        guard !Task.isCancelled, self?.running == true else { return }
                        self?.partialResult = text
                    }
                } else {
                    answer = try await AIEngine.generate(prompt, using: point)
                }
                guard let self, !Task.isCancelled else { return }
                self.result = answer
                self.partialResult = ""
                self.running = false
                if let stamp {
                    if stamp == NSPasteboard.general.changeCount { self.copy() }
                    else { self.feedback = "剪贴板有新内容，已跳过自动复制。" }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.partialResult = ""
                self?.running = false
                self?.feedback = error.localizedDescription
            }
            self?.job = nil
        }
    }

    func copy() {
        guard !running, !result.isEmpty else { return }
        do {
            try bridge.copyResult(result)
            feedback = "已复制"
        } catch { feedback = error.localizedDescription }
    }
    func cancel() {
        job?.cancel()
        job = nil
        partialResult = ""
        running = false
    }
}

private final class AIFloatingPanel: NSPanel {
    weak var workspace: AIWorkspace?
    var invocationPoint: NSPoint?

    /// SwiftUI can attach the text view before or after the borderless panel
    /// becomes key. Keep the initial responder local to this nonactivating panel.
    func focusText() {
        contentView?.layoutSubtreeIfNeeded()
        func firstText(in view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView, editor.identifier?.rawValue == "MacMouse.AI.Text" { return editor }
            for child in view.subviews {
                if let editor = firstText(in: child) { return editor }
            }
            return nil
        }
        guard let contentView, let editor = firstText(in: contentView) else { return }
        initialFirstResponder = editor
        if firstResponder !== editor { makeFirstResponder(editor) }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performClose(_ sender: Any?) { workspace?.dismiss() }
    // A nonactivating NSPanel may have no menu bar to dispatch SwiftUI shortcuts.
    private func handleSubmit(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
              (firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        if !event.isARepeat { workspace?.submit() }
        return true
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleSubmit(event) || super.performKeyEquivalent(with: event)
    }
    override func sendEvent(_ event: NSEvent) {
        if handleSubmit(event) { return }
        if event.type == .keyDown, (firstResponder as? NSTextView)?.hasMarkedText() != true {
            if event.keyCode == 53 || (event.keyCode == 13 && event.modifierFlags.contains(.command)) {
                workspace?.dismiss()
                return
            }
        }
        super.sendEvent(event)
    }
}
