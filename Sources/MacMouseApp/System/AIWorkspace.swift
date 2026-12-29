import MacMouseCore
import SwiftUI

@MainActor
final class AIWorkspace: ObservableObject {
    @Published private(set) var settings = AISettings()
    @Published var skillCategory: AISkillsView.Category = .local
    @Published private(set) var points: [AIPoint] = []
    @Published private(set) var catalog: AIModelCatalog
    @Published private(set) var otherTools: [String] = []
    @Published private(set) var scanning = false
    @Published private(set) var message: String?
    @Published private(set) var checkResults: [String: String] = [:]
    @Published private(set) var checking: String?
    var openSettings: ((SettingsSection) -> Void)?
    let privacy: PrivacyControls
    private let store: AISettingsStore
    private let preferences: UserDefaults?
    private let live: Bool
    fileprivate let codexOrganizer = CodexOrganizer()
    private static let fastOrganizerKey = "ai.organizerFastCodex"
    @Published var fastOrganizer: Bool {
        didSet {
            preferences?.set(fastOrganizer, forKey: Self.fastOrganizerKey)
            refreshOrganizerDraft()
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
    private var replacement: Task<Void, Never>?
    @Published private(set) var suspendedSession: AISession?

    init(directory: URL, live: Bool, preferences: UserDefaults? = nil, catalog: AIModelCatalog = .init()) {
        self.catalog = catalog
        privacy = PrivacyControls(defaults: preferences)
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
        guard skill?.isLocal != true, let point = available.first(where: { $0.id == id }) else { return nil }
        return catalog.configured(point, settings: settings, for: skill)
    }

    @discardableResult func update(_ change: (inout AISettings) -> Void) -> Bool {
        guard canSave else { return false }
        var next = settings
        change(&next)
        do {
            try store.save(next)
            if next.disabled != settings.disabled || next.paths != settings.paths || next.models != settings.models || next.efforts != settings.efforts ||
                next.codexSpeedPreferred != settings.codexSpeedPreferred {
                stopCheck()
                session?.cancel()
                checkResults = [:]
            }
            let previous = settings
            settings = next
            refreshOrganizerDraft()
            if previous.paths["codex"] != next.paths["codex"] {
                codexOrganizer.stop()
            } else { prepareOrganizer() }
            if let suspendedSession, let skill = suspendedSession.skill, previous.panelSkills.contains(skill) {
                let edited = next.panelSkills.first { $0.id == skill.id }
                // Removing a local recipe must not turn a retained local input into a question.
                if edited != skill, edited != nil || !skill.isLocal {
                    suspendedSession.prepare(edited, in: self, preserveInput: true)
                }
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

    func setService(_ id: String, path: String, model: String, effort: String = "", enabled: Bool,
                    makeDefault: Bool, codexSpeedPreferred: Bool? = nil) async throws {
        guard !scanning, !AIPoint.isCustom(id) || !path.isEmpty else { throw CocoaError(.fileReadUnknown) }
        if enabled && !path.isEmpty { _ = try await AIDiscovery.inspect(path: path, id: id) }
        try Task.checkCancellation()
        guard update({ new in
            new.models[id] = model.isEmpty ? nil : model
            new.setEffort(effort, for: id)
            if id == "codex", let codexSpeedPreferred {
                new.codexSpeedPreferred = codexSpeedPreferred ? true : nil
            }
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
            retained.feedback = retained.skill?.isLocal == true ? "已保留输入，点「处理」可在本机重新运行。" : "已保留输入，请确认服务后再运行。"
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

    private func refreshOrganizerDraft() {
        guard let draft = suspendedSession, draft.skill?.id == AISkill.organizeSelection.id,
              draft.skill != organizer else { return }
        draft.prepare(organizer, in: self, preserveInput: true)
    }

    fileprivate var fastCodexText: Bool {
        settings.codexSpeedPreferred == true && catalog.fastCodex != nil
    }

    func prepareOrganizer() {
        guard live else { return }
        let skill = organizer
        let builtIn = skill.id == AISkill.organizeSelection.id
        if fastCodexText && settings.defaultService == "codex" {
            codexOrganizer.warm(point("codex"), purpose: .text)
        } else {
            codexOrganizer.warm(fastOrganizer && builtIn ? point("codex", for: skill) : nil)
        }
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
        runQuick(organizer, at: location, organizing: true)
    }

    private enum SelectionAction { case organize, quick, preview }

    private func showSelection(_ skill: AISkill, from front: NSRunningApplication, at location: NSPoint,
                               on screen: NSScreen, action: SelectionAction) {
        let service = settings.service(for: skill, available: available)
        let endpoint = point(service, for: skill)
        let (window, fresh): (AIFloatingPanel, AISession)
        if action == .organize, let prepared = standby, prepared.session.skill == skill,
           prepared.session.serviceID == service {
            (window, fresh) = prepared
            standby = nil
        } else {
            (window, fresh) = makeStandby(skill)
        }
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
                let hint = front.bundleIdentifier == "com.apple.finder"
                    ? "请在访达选中一个文本文件，或将文件拖入面板。"
                    : "没有读到选中文本。可重新选择，或粘贴后运行。"
                fresh.feedback = fresh.feedback ?? hint
            } else if action != .preview {
                let current = action == .organize ? self.organizer == skill : self.quickSkills.contains(skill)
                if current, fresh.skill == skill, fresh.serviceID == service,
                   self.settings.service(for: skill, available: self.available) == service,
                   self.point(service, for: skill) == endpoint {
                    // The organizer has no file disclosure in its wheel label.
                    fresh.run(using: endpoint, preview: action == .organize && fresh.fileName != nil)
                } else {
                    fresh.feedback = "服务或 Skill 已变更，请确认后运行。"
                }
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

    private func runQuick(_ skill: AISkill, at location: NSPoint, organizing: Bool = false) {
        // Only a fresh, deliberate selection can be sent. Local recipes may
        // also transform a fresh clipboard read, never an existing draft.
        guard suspendedSession == nil, session?.running != true, session?.hasDraft != true else {
            show(at: location)
            if session?.running != true { session?.feedback = "已保留草稿。关闭面板后可重新处理选区。" }
            return
        }
        if skill.input == .selection, let front = NSWorkspace.shared.frontmostApplication,
           let screen = NSScreen.screens.first(where: { $0.frame.contains(location) }) ?? NSScreen.main {
            showSelection(skill, from: front, at: location, on: screen, action: organizing ? .organize : .quick)
            return
        }
        let old = session
        show(skill: skill, at: location)
        guard let session, old !== session, session.skill == skill,
              skill.input == .selection || (skill.isLocal && skill.input == .clipboard) else { return }
        if !session.input.isEmpty {
            session.run(using: point(session.serviceID, for: skill))
        } else if session.feedback == nil {
            session.feedback = "没有读到选中文本。可重新选择，或粘贴后运行。"
        }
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
        if suspendedSession == nil, let selected = skill ?? settings.preferredSkill, selected.input == .selection,
           let front = NSWorkspace.shared.frontmostApplication {
            showSelection(selected, from: front, at: location, on: screen, action: .preview)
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
        guard let session else { return }
        session.run(using: point(session.serviceID, for: session.skill))
    }

    fileprivate func cancelReview() -> Bool {
        guard let session, session.review != nil else { return false }
        session.cancelReview()
        return true
    }

    func replace() {
        guard replacement == nil, let session, let panel, !session.running,
              session.canReplace, !session.result.isEmpty else { return }
        let text = session.result
        session.canReplace = false
        panel.orderOut(nil)
        replacement = Task { @MainActor [weak self, weak session, weak panel] in
            guard let self, let session, let panel, self.session === session, self.panel === panel,
                  !Task.isCancelled else { return }
            do {
                try await session.bridge.replaceSelection(with: text)
                guard !Task.isCancelled, self.session === session, self.panel === panel else { return }
                self.dismiss()
            } catch {
                guard !Task.isCancelled, self.session === session, self.panel === panel else { return }
                self.replacement = nil
                session.feedback = error.localizedDescription
                // The user may now be typing into a different app. Leave focus there.
                panel.orderFrontRegardless()
            }
        }
    }

    func dismiss() {
        replacement?.cancel()
        replacement = nil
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
    struct SendReview: Equatable {
        let endpoint: AIPoint
        let skill: AISkill?
        let prompt: String
        var model: String { endpoint.model.isEmpty ? "命令行工具的默认模型" : endpoint.model }
    }
    @Published private(set) var review: SendReview?
    @Published var skill: AISkill?
    @Published var serviceID: String?
    @Published var input = ""
    @Published private(set) var fileName: String?
    @Published var result = ""
    @Published private(set) var partialResult = ""
    @Published var canReplace = false
    @Published var feedback: String?
    @Published private(set) var running = false
    let bridge: AITextBridge
    private var job: Task<Void, Never>?
    private weak var workspace: AIWorkspace?
    private var source: AISkill.Input = .manual
    private var selectedApp: String?
    private static let selectionDenied = "已禁止读取该应用的选文。可手动输入，或在「隐私与数据」中调整。"
    var hasDraft: Bool { review != nil || (source == .manual && !input.isEmpty && result.isEmpty) }
    @Published private(set) var importingFile = false
    var readingSelection: Bool { running && input.isEmpty && !importingFile }

    init(bridge: AITextBridge = AITextBridge()) {
        self.bridge = bridge
    }

    func detachSelection() {
        review = nil
        bridge.reset()
        canReplace = false
        source = .manual
        selectedApp = nil
        fileName = nil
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
        readSelection(app: front.bundleIdentifier, read: { [bridge] in
            try await bridge.captureInput(for: front)
        }, completion: completion)
    }

    func readSelection(app: String?, read: @escaping @MainActor () async throws -> AITextBridge.Input?,
                       completion: @escaping @MainActor () -> Void) {
        guard readingSelection, job == nil else { return }
        job = startInteractive { [weak self] in
            guard let self else { return }
            let allowed = workspace?.privacy.allows(.selection, app: app) == true
            var captured: AITextBridge.Input?
            do {
                if allowed { captured = try await read() }
            } catch let error as FinderBasketSelection.Failure {
                guard !Task.isCancelled else { return }
                feedback = switch error {
                case .changed: "访达选区已改变，请重新选择文件。"
                case .unavailable: "无法读取访达选区。请将文本文件拖入面板。"
                case .permission: "请在「隐私与安全 → 自动化」中允许访问访达，或将文本文件拖入面板。"
                case .retry: "已获访达权限，请重新选择文件并再次运行。"
                }
            } catch {
                guard !Task.isCancelled else { return }
                feedback = error.localizedDescription
            }
            guard !Task.isCancelled, readingSelection else { return }
            if !allowed || workspace?.privacy.allows(.selection, app: app) != true {
                bridge.reset()
                feedback = Self.selectionDenied
            } else if let captured {
                source = .selection
                selectedApp = app
                switch captured {
                case .text(let text):
                    input = text
                    canReplace = bridge.canReplace
                case .file(let file):
                    bridge.reset()
                    canReplace = false
                    fileName = file.name
                    input = file.text
                }
            }
            job = nil
            running = false
            completion()
        }
    }

    func prepare(_ next: AISkill?, in ai: AIWorkspace, preserveInput: Bool = false) {
        guard !running, review == nil else { return }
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
            if newSource != source, fileName == nil {
                detachSelection()
                feedback = "已保留当前输入。"
            }
            return
        }
        detachSelection()
        input = ""
        switch newSource {
        case .selection:
            guard let front = NSWorkspace.shared.frontmostApplication else { return }
            guard ai.privacy.allows(.selection, app: front.bundleIdentifier) else {
                feedback = Self.selectionDenied
                return
            }
            // Finder requires an asynchronous, typed selection read before the
            // panel takes focus. Never fall back to inserting its AX file path.
            if front.bundleIdentifier != "com.apple.finder", let text = bridge.captureSelection(from: front) {
                source = .selection
                selectedApp = front.bundleIdentifier
                input = text
                canReplace = bridge.canReplace
            }
        case .clipboard: readClipboard()
        case .manual: break
        }
    }

    func pasteInput() {
        if let board = bridge.clipboardFileBoard { importFiles(from: board) }
        else { readClipboard() }
    }

    // Dragging or pasting a file prepares a manual draft. It is never a
    // shortcut invocation and must not start a request or overwrite a draft.
    func importFiles(from board: NSPasteboard) {
        guard !running, review == nil else { return }
        guard !hasDraft else {
            feedback = "已保留草稿。请先清空输入，再导入文件。"
            return
        }
        let urls: [URL]
        do { urls = try AITextBridge.fileURLs(from: board) }
        catch { feedback = error.localizedDescription; return }
        importingFile = true
        running = true
        feedback = nil
        job = startInteractive { [weak self] in
            guard let self else { return }
            do {
                let file = try await AIFileInput.read(urls)
                guard !Task.isCancelled else { return }
                detachSelection()
                result = ""
                input = file.text
                fileName = file.name
                feedback = nil
            } catch {
                guard !Task.isCancelled else { return }
                feedback = error.localizedDescription
            }
            importingFile = false
            running = false
            job = nil
        }
    }

    func readClipboard() {
        guard !running, review == nil else { return }
        do {
            let text = try bridge.readClipboardText()
            detachSelection()
            source = .clipboard
            canReplace = false
            result = ""
            input = text
            feedback = nil
        } catch {
            feedback = error.localizedDescription
        }
    }

    private func permittedSource() -> Bool {
        guard source != .selection || workspace?.privacy.allows(.selection, app: selectedApp) == true else {
            detachSelection()
            input = ""
            feedback = Self.selectionDenied
            return false
        }
        return true
    }

    func run(using point: AIPoint?, preview: Bool = false) {
        guard !running, review == nil, permittedSource(),
              !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let skill, let operations = skill.operations {
            guard skill.isValid else {
                feedback = "请检查本机处理步骤。"
                return
            }
            let text = input
            process { try await TextOperation.process(operations, text: text) }
            return
        }
        guard let point else {
            feedback = "请先选择可用的 AI 服务。"
            return
        }
        let prompt = skill == nil ? input : skill?.prompt(with: input)
        guard input.utf8.count <= 65536, let prompt else {
            feedback = "文本过长，请缩短输入或减少提示词里的占位符。"
            return
        }
        let current = workspace?.settings.skills.first { $0.id == skill?.id }
        let organizer = skill?.id == AISkill.organizeSelection.id ? workspace?.organizer : nil
        if preview || skill?.sending == .confirm || current?.sending == .confirm || organizer?.sending == .confirm {
            review = SendReview(endpoint: point, skill: skill, prompt: prompt)
            feedback = nil
            return
        }
        generate(prompt, using: point)
    }

    func cancelReview() { review = nil }

    func confirmSend() {
        guard let pending = review, !running else { return }
        review = nil
        guard permittedSource() else { return }
        let prompt = skill == nil ? input : skill?.prompt(with: input)
        guard pending.skill == skill, prompt?.utf8.elementsEqual(pending.prompt.utf8) == true,
              workspace?.point(serviceID, for: skill) == pending.endpoint else {
            feedback = "服务、模型或内容已变化，请重新预览。"
            return
        }
        generate(pending.prompt, using: pending.endpoint)
    }

    private func generate(_ prompt: String, using point: AIPoint) {
        let rewrite = skill?.id == AISkill.organizeSelection.id
        let fastRewrite = rewrite && skill?.serviceID == "codex" && workspace?.fastOrganizer == true
        let streaming = point.id == "codex" && (fastRewrite || workspace?.fastCodexText == true)
        let organizer = streaming ? workspace?.codexOrganizer : nil
        process { [weak self] in
            if let organizer {
                return try await organizer.generate(prompt, using: point, purpose: rewrite ? .rewrite : .text) { [weak self] text in
                    guard !Task.isCancelled, self?.running == true else { return }
                    self?.partialResult = text
                }
            }
            return try await AIEngine.generate(prompt, using: point)
        }
    }

    private func process(_ operation: @escaping @MainActor @Sendable () async throws -> String) {
        let stamp = skill?.output == .copy ? bridge.clipboardChangeCount : nil
        running = true
        feedback = nil
        result = ""
        partialResult = ""
        job = startInteractive { [weak self] in
            do {
                let answer = try await operation()
                guard let self, !Task.isCancelled else { return }
                self.result = answer
                self.partialResult = ""
                self.running = false
                if let stamp {
                    if stamp == self.bridge.clipboardChangeCount { self.copy() }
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
        review = nil
        importingFile = false
        job?.cancel()
        job = nil
        partialResult = ""
        running = false
    }
}

extension TextOperation {
    @concurrent static func process(_ operations: [Self], text: String) async throws -> String {
        try Task.checkCancellation()
        return try apply(operations, to: text)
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
}
