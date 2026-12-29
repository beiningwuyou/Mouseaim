import Foundation

public enum SettingsSection: String, CaseIterable, Codable, Sendable, Identifiable {
    case general
    case scroll
    case keys
    case menu
    case panel
    case library
    case rules
    case aiServices, skills
    case basket, clipboard, phrases, capture, recording, privacy

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "通用"
        case .scroll: return "鼠标滚动"
        case .keys: return "按键与手势"
        case .menu: return "访达右键菜单"
        case .basket: return "中转站"
        case .clipboard: return "剪贴板"
        case .phrases: return "常用语"
        case .capture: return "截图与贴图"
        case .recording: return "屏幕录制"
        case .privacy: return "隐私与数据"
        case .panel: return "快捷面板"
        case .library: return "动作库"
        case .rules: return "应用规则"
        case .aiServices: return "AI 服务"
        case .skills: return "自定义 Skill"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .scroll: return "arrow.up.arrow.down"
        case .keys: return "computermouse"
        case .menu: return "list.bullet.rectangle"
        case .basket: return "tray.full"
        case .clipboard: return "clipboard"
        case .phrases: return "text.quote"
        case .capture: return "camera.viewfinder"
        case .recording: return "record.circle"
        case .privacy: return "hand.raised"
        case .panel: return "circle.hexagongrid"
        case .library: return "command"
        case .rules: return "macwindow"
        case .aiServices: return "terminal"
        case .skills: return "wand.and.stars"
        }
    }
}

public enum MouseFinish: String, CaseIterable, Codable, Sendable, Identifiable {
    case black
    case moon

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .black: return "黑色"
        case .moon: return "月光白"
        }
    }
}

public enum MouseDeviceScope: String, CaseIterable, Codable, Sendable, Identifiable {
    case harpeAceOnly
    case allExternalMice

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .harpeAceOnly: return "仅 ROG 龙鳞 Ace"
        case .allExternalMice: return "全部外接鼠标"
        }
    }
}

public enum MouseButtonID: String, CaseIterable, Codable, Sendable, Identifiable {
    case left
    case right
    case middle
    case front
    case back

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .left: return "左键"
        case .right: return "右键"
        case .middle: return "中键"
        case .front: return "前侧键"
        case .back: return "后侧键"
        }
    }

    /// Standard HID button number (1...5).
    public var hidNumber: Int {
        switch self {
        case .left: return 1
        case .right: return 2
        case .middle: return 3
        case .back: return 4
        case .front: return 5
        }
    }

    /// CGEvent mouseEventButtonNumber (0-based).
    public var cgButtonNumber: Int64 {
        switch self {
        case .left: return 0
        case .right: return 1
        case .middle: return 2
        case .back: return 3
        case .front: return 4
        }
    }

    public static func from(cgButtonNumber: Int64) -> MouseButtonID? {
        switch cgButtonNumber {
        case 0: return .left
        case 1: return .right
        case 2: return .middle
        case 3: return .back
        case 4: return .front
        default: return nil
        }
    }
}

public enum GestureDirection: String, CaseIterable, Codable, Sendable, Identifiable {
    case left
    case right
    case up
    case down

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .left: return "向左"
        case .right: return "向右"
        case .up: return "向上"
        case .down: return "向下"
        }
    }

    public var symbolName: String {
        switch self {
        case .left: return "arrow.left"
        case .right: return "arrow.right"
        case .up: return "arrow.up"
        case .down: return "arrow.down"
        }
    }
}

public enum FinderScene: String, CaseIterable, Codable, Sendable, Identifiable {
    case space
    case file
    case folder
    case many

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .space: return "空白处"
        case .file: return "单个文件"
        case .folder: return "文件夹"
        case .many: return "多选文件"
        }
    }
}

public enum PanelContext: String, CaseIterable, Codable, Sendable, Identifiable {
    case finder
    case browser
    case global

    static func automatic(_ identifier: String?) -> Self {
        if identifier?.lowercased() == "com.apple.finder" { return .finder }
        return BrowserFamily.match(identifier) == nil ? .global : .browser
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .finder: return "访达"
        case .browser: return "浏览器"
        case .global: return "其他应用"
        }
    }
}

public enum MenuLevel: String, CaseIterable, Codable, Sendable, Identifiable {
    case main
    case more

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .main: return "主菜单"
        case .more: return "更多操作"
        }
    }
}

public enum CustomActionType: String, CaseIterable, Codable, Sendable, Identifiable {
    // Decode legacy actions for export and removal, but never offer or execute them.
    public static let allCases: [CustomActionType] = [.openApp, .appleShortcut, .openURL]
    case shortcut = "键盘快捷键"
    case openApp = "打开应用"
    case appleShortcut = "快捷指令"
    case openURL = "打开网址"

    public var id: String { rawValue }

    public var placeholder: String {
        switch self {
        case .shortcut: return "旧动作已停用"
        case .openApp: return "应用名称，例如 Visual Studio Code"
        case .appleShortcut: return "快捷指令名称"
        case .openURL: return "https://…"
        }
    }

    public var symbolName: String {
        switch self {
        case .shortcut: return "keyboard"
        case .openApp: return "macwindow"
        case .appleShortcut: return "command"
        case .openURL: return "globe"
        }
    }
}

public struct ActionDescriptor: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let shortTitle: String
    public let symbolName: String
    public let hasSubmenuHint: Bool

    public init(id: String, title: String, shortTitle: String? = nil, symbolName: String, hasSubmenuHint: Bool = false) {
        self.id = id
        self.title = title
        self.shortTitle = shortTitle ?? title
        self.symbolName = symbolName
        self.hasSubmenuHint = hasSubmenuHint
    }
}

public enum ActionCatalog {
    /// The shared panel stays independent of Finder selections and per-app wheels.
    public static let dailyToolIDs = [
        "organize", "quickSkills", "phrases", "commands", "fullScreenshot", "fullRecord",
        "pageOCR", "translateArea", "translateObject", "clipboard"
    ]
    // Put these below the shared wheel unless the user moved them into a sector.
    public static let pointerTools = ["pinClipboard", "paste"]
    public static let sharedToolChoices = dailyToolIDs + ["ai", "localSkill"] + pointerTools
    public static let quickToolIDs = Set(sharedToolChoices + ["screen", "snip", "record", "translatePage", "browserExtensions"])

    public static let builtInList: [ActionDescriptor] = [
        .init(id: "native", title: "系统默认", symbolName: "computermouse"),
        .init(id: "none", title: "未分配", symbolName: "nosign"),
        .init(id: "back", title: "后退", symbolName: "arrow.left"),
        .init(id: "forward", title: "前进", symbolName: "arrow.right"),
        .init(id: "panel", title: "快捷面板", symbolName: "circle.hexagongrid"),
        .init(id: "prev", title: "上一个桌面", symbolName: "rectangle.on.rectangle"),
        .init(id: "next", title: "下一个桌面", symbolName: "rectangle.on.rectangle"),
        .init(id: "mission", title: "调度中心", symbolName: "square.grid.2x2"),
        .init(id: "expose", title: "应用窗口", symbolName: "macwindow.on.rectangle"),
        .init(id: "desk", title: "显示桌面", symbolName: "menubar.dock.rectangle"),
        .init(id: "screen", title: "系统截图", symbolName: "viewfinder"),
        .init(id: "region", title: "长按拖动框选", symbolName: "camera.viewfinder"),
        .init(id: "snip", title: "框选截屏", shortTitle: "截屏", symbolName: "camera.viewfinder"),
        .init(id: "record", title: "区域录屏", shortTitle: "录屏", symbolName: "record.circle"),
        .init(id: "translateObject", title: "翻译所选", symbolName: "character.cursor.ibeam"),
        .init(id: "translateArea", title: "框选翻译", symbolName: "translate"),
        .init(id: "pageOCR", title: "框选识字", symbolName: "text.viewfinder"),
        .init(id: "fullScreenshot", title: "全屏截图", symbolName: "camera.viewfinder"),
        .init(id: "fullRecord", title: "全屏录像", symbolName: "record.circle"),
        .init(id: "organize", title: "整理当前文段", shortTitle: "整理文段", symbolName: "text.badge.checkmark"),
        .init(id: "quickSkills", title: "快捷 Skill", symbolName: "wand.and.stars", hasSubmenuHint: true),
        .init(id: "browserExtensions", title: "扩展列表", symbolName: "puzzlepiece.extension"),
        .init(id: "translatePage", title: "翻译网页", symbolName: "globe"),
        .init(id: "ai", title: "AI 浮动面板", shortTitle: "AI 面板", symbolName: "sparkles"),
        .init(id: "phrases", title: "常用 Prompt", symbolName: "text.quote", hasSubmenuHint: true),
        .init(id: "localSkill", title: "本机处理", symbolName: "text.badge.plus"),
        .init(id: "clipboard", title: "剪贴板历史", shortTitle: "剪贴板", symbolName: "clipboard"),
        .init(id: "pinClipboard", title: "贴出剪贴板图片", shortTitle: "贴图", symbolName: "pin"),
        .init(id: "search", title: "聚焦搜索", symbolName: "magnifyingglass"),
        .init(id: "copy", title: "复制", symbolName: "doc.on.doc"),
        .init(id: "paste", title: "粘贴", symbolName: "doc.on.clipboard"),
        .init(id: "cut", title: "剪切", symbolName: "scissors"),
        .init(id: "undo", title: "撤销", symbolName: "arrow.uturn.backward"),
        .init(id: "save", title: "保存", symbolName: "square.and.arrow.down"),
        .init(id: "all", title: "全选", symbolName: "selection.pin.in.out"),
        .init(id: "close", title: "关闭窗口", symbolName: "xmark"),
        .init(id: "newtab", title: "新建标签页", symbolName: "plus"),
        .init(id: "restoreTab", title: "恢复标签页", symbolName: "arrow.counterclockwise"),
        .init(id: "closeTab", title: "关闭标签页", symbolName: "xmark.square"),
        .init(id: "url", title: "复制网址", symbolName: "link"),
        .init(id: "refresh", title: "重新载入", symbolName: "arrow.clockwise"),
        .init(id: "zoom", title: "放大", symbolName: "plus.magnifyingglass"),
        .init(id: "new", title: "新建文件", symbolName: "doc.badge.plus", hasSubmenuHint: true),
        .init(id: "md", title: "新建 Markdown", shortTitle: "新建 MD", symbolName: "doc.text"),
        .init(id: "text", title: "新建文本文稿", shortTitle: "新建文本", symbolName: "doc.plaintext"),
        .init(id: "path", title: "复制完整路径", shortTitle: "复制路径", symbolName: "link"),
        .init(id: "filename", title: "复制文件名", symbolName: "character.cursor.ibeam"),
        .init(id: "stem", title: "复制不含扩展名的文件名", shortTitle: "复制主名", symbolName: "doc"),
        .init(id: "content", title: "复制文件内容", shortTitle: "复制内容", symbolName: "doc.on.clipboard"),
        .init(id: "rename", title: "批量重命名", symbolName: "pencil.and.list.clipboard"),
        .init(id: "terminal", title: "在终端中打开", shortTitle: "打开终端", symbolName: "terminal"),
        .init(id: "app", title: "打开方式", symbolName: "arrow.up.forward.app", hasSubmenuHint: true),
        .init(id: "favorites", title: "常用目录", symbolName: "folder"),
        .init(id: "fileBasket", title: "显示中转站", shortTitle: "中转站", symbolName: "basket"),
        .init(id: "addToBasket", title: "添加至中转站", shortTitle: "加入中转站", symbolName: "basket.fill"),
        .init(id: "moveTo", title: "移动到…", shortTitle: "移动到", symbolName: "arrow.up.folder"),
        .init(id: "copyTo", title: "复制到…", shortTitle: "复制到", symbolName: "doc.on.doc"),
        .init(id: "saveClipboard", title: "将剪贴板保存为文件", shortTitle: "保存剪贴板", symbolName: "doc.on.clipboard", hasSubmenuHint: true),
        .init(id: "commands", title: "快捷指令", symbolName: "square.stack.3d.up", hasSubmenuHint: true),
        .init(id: "createFolder", title: "新建文件夹", symbolName: "folder.badge.plus"),
        .init(id: "spaces", title: "跟手切换桌面", symbolName: "rectangle.split.2x1"),
        .init(id: "pan", title: "自由平移", symbolName: "hand.draw"),
        .init(id: "dirs", title: "方向手势", symbolName: "arrow.up.and.down.and.arrow.left.and.right")
    ]

    public static let builtInByID: [String: ActionDescriptor] = Dictionary(
        uniqueKeysWithValues: builtInList.map { ($0.id, $0) }
    )

    public static let radialSlotNames: [String] = [
        "正上方", "右上方", "正右方", "右下方", "正下方", "左下方", "正左方", "左上方"
    ]

    public static func descriptor(for id: String, customActions: [String: CustomAction]) -> ActionDescriptor {
        if let tool = BrowserTool(id: id) {
            return ActionDescriptor(id: id, title: tool.name, shortTitle: tool.shortName, symbolName: "puzzlepiece.extension")
        }
        if id.hasPrefix("kbd-") || customActions[id]?.type == .shortcut {
            return ActionDescriptor(id: id, title: "旧动作已停用", shortTitle: "已停用", symbolName: "nosign")
        }
        if let builtIn = builtInByID[id] {
            return builtIn
        }
        if let custom = customActions[id] {
            return ActionDescriptor(id: id, title: custom.name, shortTitle: custom.name, symbolName: custom.type.symbolName)
        }
        return ActionDescriptor(id: id, title: "未分配", symbolName: "nosign")
    }

    public static func assignableActionIDs(
        customActions: [String: CustomAction],
        excluding: Set<String> = []
    ) -> [String] {
        let excluded = excluding.union(["spaces", "pan", "dirs", "native", "none", "region"])
        let customIDs = customActions.keys.filter { !($0.hasPrefix("kbd-")) && customActions[$0]?.type != .shortcut }.sorted()
        let builtIns = builtInList.map(\.id)
        return (customIDs + builtIns).filter { !excluded.contains($0) }
    }
}

public struct KeyBinding: Codable, Equatable, Sendable {
    public var click: String
    public var hold: String
    public var drag: String
    public var left: String
    public var right: String
    public var up: String
    public var down: String
    // Legacy `up` belongs to direct drag gestures. Enabling a hold shortcut
    // must never silently reactivate an old vertical drag assignment.
    private var holdUpAction: String?
    public var holdUp: String {
        get { holdUpAction ?? "none" }
        set { holdUpAction = newValue == "none" ? nil : newValue }
    }
    // Keep older configurations and exports decodable. Each button retains
    // its own sensitivity when switching between drag actions.
    private var swipeSpeedPercent: Int?
    public var desktopSpeed: Int {
        get { min(200, max(40, swipeSpeedPercent ?? 100)) }
        set { swipeSpeedPercent = newValue == 100 ? nil : min(200, max(40, newValue)) }
    }

    public init(
        click: String,
        hold: String = "none",
        drag: String = "native",
        left: String = "prev",
        right: String = "next",
        up: String = "none",
        down: String = "none",
        holdUp: String = "none"
    ) {
        self.click = click
        self.hold = hold
        self.drag = drag
        self.left = left
        self.right = right
        self.up = up
        self.down = down
        self.holdUp = holdUp
    }

    public func action(for direction: GestureDirection) -> String {
        switch direction {
        case .left: return left
        case .right: return right
        case .up: return drag == "spaces" ? "none" : up
        case .down: return drag == "spaces" ? "none" : down
        }
    }

    public mutating func setAction(_ actionID: String, for direction: GestureDirection) {
        switch direction {
        case .left: left = actionID
        case .right: right = actionID
        case .up: up = actionID
        case .down: down = actionID
        }
    }

    public var isPureNative: Bool {
        click == "native" && hold == "none" && drag == "native" && holdUp == "none"
    }

    public var usesDesktopSwipe: Bool {
        drag == "spaces" && (left == "prev" || left == "next" || right == "prev" || right == "next")
    }
}

public struct FinderMenuEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var enabled: Bool
    public var level: MenuLevel
    public var customTitle: String

    public init(id: String, enabled: Bool = true, level: MenuLevel = .main, customTitle: String = "") {
        self.id = id
        self.enabled = enabled
        self.level = level
        self.customTitle = customTitle
    }

    public func displayTitle(customActions: [String: CustomAction]) -> String {
        let trimmed = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return ActionCatalog.descriptor(for: id, customActions: customActions).title
    }
}

public struct CustomAction: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var type: CustomActionType
    public var target: String

    public init(id: String, name: String, type: CustomActionType, target: String) {
        self.id = id
        self.name = name
        self.type = type
        self.target = target
    }
}

public struct AppRule: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var bundleIdentifier: String?
    // Missing overrides inherit current settings, including automatic browser detection.
    public var profile: PanelContext?
    public var gestureEnabled: Bool?
    public var scrollEnabled: Bool?
    public var doubleRightClickToCollect: Bool?
    public var rightHoldCaptureEnabled: Bool?

    public init(
        id: String = UUID().uuidString,
        name: String,
        bundleIdentifier: String? = nil,
        profile: PanelContext? = nil,
        gestureEnabled: Bool? = nil,
        scrollEnabled: Bool? = nil,
        doubleRightClickToCollect: Bool? = nil,
        rightHoldCaptureEnabled: Bool? = nil
    ) {
        self.id = id
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.profile = profile
        self.gestureEnabled = gestureEnabled
        self.scrollEnabled = scrollEnabled
        self.doubleRightClickToCollect = doubleRightClickToCollect
        self.rightHoldCaptureEnabled = rightHoldCaptureEnabled
    }

    public mutating func copyOverrides(from source: AppRule?) {
        profile = source?.profile
        gestureEnabled = source?.gestureEnabled
        scrollEnabled = source?.scrollEnabled
        doubleRightClickToCollect = source?.doubleRightClickToCollect
        rightHoldCaptureEnabled = source?.rightHoldCaptureEnabled
    }

    // The previous release requires all three legacy values. Keep the configuration
    // readable after a rollback, while remembering which fields follow global settings.
    private enum CodingKeys: CodingKey {
        case id, name, bundleIdentifier, profile, gestureEnabled, scrollEnabled
        case inheritsProfile, inheritsGestures, inheritsScrolling
        case doubleRightClickToCollect, rightHoldCaptureEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        bundleIdentifier = try c.decodeIfPresent(String.self, forKey: .bundleIdentifier)
        if try c.decodeIfPresent(Bool.self, forKey: .inheritsProfile) != true {
            profile = try c.decodeIfPresent(PanelContext.self, forKey: .profile)
        }
        if try c.decodeIfPresent(Bool.self, forKey: .inheritsGestures) != true {
            gestureEnabled = try c.decodeIfPresent(Bool.self, forKey: .gestureEnabled)
        }
        if try c.decodeIfPresent(Bool.self, forKey: .inheritsScrolling) != true {
            scrollEnabled = try c.decodeIfPresent(Bool.self, forKey: .scrollEnabled)
        }
        doubleRightClickToCollect = try c.decodeIfPresent(Bool.self, forKey: .doubleRightClickToCollect)
        rightHoldCaptureEnabled = try c.decodeIfPresent(Bool.self, forKey: .rightHoldCaptureEnabled)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(bundleIdentifier, forKey: .bundleIdentifier)
        try c.encode(profile ?? .automatic(bundleIdentifier), forKey: .profile)
        try c.encode(gestureEnabled ?? true, forKey: .gestureEnabled)
        try c.encode(scrollEnabled ?? true, forKey: .scrollEnabled)
        if profile == nil { try c.encode(true, forKey: .inheritsProfile) }
        if gestureEnabled == nil { try c.encode(true, forKey: .inheritsGestures) }
        if scrollEnabled == nil { try c.encode(true, forKey: .inheritsScrolling) }
        try c.encodeIfPresent(doubleRightClickToCollect, forKey: .doubleRightClickToCollect)
        try c.encodeIfPresent(rightHoldCaptureEnabled, forKey: .rightHoldCaptureEnabled)
    }
}

public struct RenamePreset: Codable, Equatable, Sendable {
    public var ruleType: RenameRuleKind
    public var base: String
    public var start: Int
    public var digits: Int
    public var replaceWith: String

    public init(
        ruleType: RenameRuleKind = .sequence,
        base: String = "项目素材_",
        start: Int = 1,
        digits: Int = 3,
        replaceWith: String = ""
    ) {
        self.ruleType = ruleType
        self.base = base
        self.start = start
        self.digits = digits
        self.replaceWith = replaceWith
    }
}

public struct MacMousePreferences: Codable, Equatable, Sendable {
    public var finish: MouseFinish
    public var deviceScope: MouseDeviceScope
    public var smoothScroll: Bool
    public var scrollSpeed: Int
    public var scrollInertia: Int
    public var reverseScroll: Bool
    public var holdDelayMs: Int
    public var trackpadHoldDelayMs: Int
    public var trackpadPanelEnabled: Bool
    public var dragThresholdPx: Int
    public var launchAtLogin: Bool
    public var clipboardHistoryEnabled: Bool
    public var fileBasketEnabled = true
    public var doubleRightClickToCollect = true
    public var rightHoldCaptureEnabled = true
    // Distance in logical screen points. Preserve the original five-point drag boundary.
    public var rightDragThreshold = 5
    public var collectButton: BasketDragButton = .off
    public var collectionSources = Set(BasketSource.allCases)
    public var basketDragButton: BasketDragButton = .back
    public var shakeToShowBasket = false
    public var copyScreenshotImmediately: Bool
    public var enabled: Bool
    public var lastSection: SettingsSection

    public init(
        finish: MouseFinish = .moon,
        deviceScope: MouseDeviceScope = .allExternalMice,
        smoothScroll: Bool = true,
        scrollSpeed: Int = 55,
        scrollInertia: Int = 38,
        reverseScroll: Bool = false,
        holdDelayMs: Int = 350,
        trackpadHoldDelayMs: Int? = nil,
        trackpadPanelEnabled: Bool = true,
        dragThresholdPx: Int = 22,
        launchAtLogin: Bool = false,
        clipboardHistoryEnabled: Bool = false,
        copyScreenshotImmediately: Bool = true,
        enabled: Bool = true,
        lastSection: SettingsSection = .keys
    ) {
        self.finish = finish
        self.deviceScope = deviceScope
        self.smoothScroll = smoothScroll
        self.scrollSpeed = scrollSpeed
        self.scrollInertia = scrollInertia
        self.reverseScroll = reverseScroll
        self.holdDelayMs = holdDelayMs
        self.trackpadHoldDelayMs = trackpadHoldDelayMs ?? holdDelayMs
        self.trackpadPanelEnabled = trackpadPanelEnabled
        self.dragThresholdPx = dragThresholdPx
        self.launchAtLogin = launchAtLogin
        self.clipboardHistoryEnabled = clipboardHistoryEnabled
        self.copyScreenshotImmediately = copyScreenshotImmediately
        self.enabled = enabled
        self.lastSection = lastSection
    }

    private enum CodingKeys: String, CodingKey {
        case finish, deviceScope, smoothScroll, scrollSpeed, scrollInertia
        case reverseScroll, holdDelayMs, trackpadPanelEnabled, dragThresholdPx, launchAtLogin, enabled, lastSection
        case clipboardHistoryEnabled, copyScreenshotImmediately, fileBasketEnabled, basketDragButton, shakeToShowBasket
        case doubleRightClickToCollect, rightHoldCaptureEnabled, trackpadHoldDelayMs, rightDragThreshold
        case collectButton, collectionSources
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        finish = .moon // Old "black" exports are still accepted.
        deviceScope = try c.decodeIfPresent(MouseDeviceScope.self, forKey: .deviceScope) ?? .allExternalMice
        smoothScroll = try c.decodeIfPresent(Bool.self, forKey: .smoothScroll) ?? true
        scrollSpeed = try c.decodeIfPresent(Int.self, forKey: .scrollSpeed) ?? 55
        scrollInertia = try c.decodeIfPresent(Int.self, forKey: .scrollInertia) ?? 38
        reverseScroll = try c.decodeIfPresent(Bool.self, forKey: .reverseScroll) ?? false
        holdDelayMs = try c.decodeIfPresent(Int.self, forKey: .holdDelayMs) ?? 350
        trackpadHoldDelayMs = try c.decodeIfPresent(Int.self, forKey: .trackpadHoldDelayMs) ?? holdDelayMs
        trackpadPanelEnabled = try c.decodeIfPresent(Bool.self, forKey: .trackpadPanelEnabled) ?? true
        dragThresholdPx = try c.decodeIfPresent(Int.self, forKey: .dragThresholdPx) ?? 22
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        // Only legacy configurations without this field used opt-out history.
        clipboardHistoryEnabled = try c.decodeIfPresent(Bool.self, forKey: .clipboardHistoryEnabled) ?? true
        fileBasketEnabled = try c.decodeIfPresent(Bool.self, forKey: .fileBasketEnabled) ?? true
        doubleRightClickToCollect = try c.decodeIfPresent(Bool.self, forKey: .doubleRightClickToCollect) ?? true
        rightHoldCaptureEnabled = try c.decodeIfPresent(Bool.self, forKey: .rightHoldCaptureEnabled) ?? true
        rightDragThreshold = try c.decodeIfPresent(Int.self, forKey: .rightDragThreshold) ?? 5
        collectButton = try c.decodeIfPresent(BasketDragButton.self, forKey: .collectButton) ?? .off
        collectionSources = try c.decodeIfPresent(Set<BasketSource>.self, forKey: .collectionSources) ?? Set(BasketSource.allCases)
        basketDragButton = try c.decodeIfPresent(BasketDragButton.self, forKey: .basketDragButton) ?? .back
        shakeToShowBasket = try c.decodeIfPresent(Bool.self, forKey: .shakeToShowBasket) ?? false
        copyScreenshotImmediately = try c.decodeIfPresent(Bool.self, forKey: .copyScreenshotImmediately) ?? true
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        lastSection = try c.decodeIfPresent(SettingsSection.self, forKey: .lastSection) ?? .keys
    }
}

/// Keep the original directional bindings when a user hides the ring or a single item.
public struct PanelOptions: Codable, Equatable, Sendable {
    public var showWheel = true
    public var showTools = true
    public var hiddenSlots = Set<Int>()
    public var tools = RadialWheelMath.utilityIDs
    public init() {}
}

/// Tool indices follow the final wheel slot. Legacy per-app layouts have eight fixed directions.
public struct PanelLayout: Equatable, Sendable {
    public let slots: [String]
    public let tools: [String]
    public var hasWheel: Bool { slots.contains { $0 != "none" } }
    public var isEmpty: Bool { !hasWheel && tools.isEmpty }
    public static let maxTools = 8
    public static let maxWheelTools = 5

    public init(slots: [String], tools: [String], sharedWheel: Bool = false) {
        let count = sharedWheel ? ActionCatalog.dailyToolIDs.count : 8
        self.slots = Array(slots.prefix(count)) + Array(repeating: "none", count: max(0, count - slots.count))
        var seen = Set<String>()
        self.tools = Array(tools.filter { $0 != "none" && seen.insert($0).inserted }.prefix(Self.maxTools))
    }
}

public struct MacMouseConfiguration: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 5

    public var schemaVersion: Int
    public var keys: [MouseButtonID: KeyBinding]
    public var menu: [FinderScene: [FinderMenuEntry]]
    public var wheels: [PanelContext: [String]]
    /// Optional so older configurations decode without a migration.
    public private(set) var panelOverrides: [PanelContext: PanelOptions]?
    // Explicit shared tool orders migrate from the old strip to the wheel.
    private var appPanelsEnabled: Bool?
    private var sharedToolIDs: [String]?
    private var systemSkillActionIDs: [String]?
    public var browserTools: [String]?
    public var browserShortcuts: [String: [String: String]]?
    public static let browserDefaults = ["translatePage", "url", "browserExtensions"]

    public var browserRow: [String] {
        var seen = Set<String>()
        return Array((browserTools ?? Self.browserDefaults).filter {
            (Self.browserDefaults.contains($0) || BrowserTool(id: $0) != nil) && seen.insert($0).inserted
        }.prefix(PanelLayout.maxWheelTools))
    }

    public var usesAppPanels: Bool {
        get { appPanelsEnabled == true }
        set { appPanelsEnabled = newValue ? true : nil }
    }

    /// These commands can run from a menu without a Finder selection or an AI session.
    public static let systemSkillBuiltIns = [
        "search", "mission", "desk", "expose", "prev", "next",
        "fileBasket", "favorites", "snip", "pageOCR", "translateArea", "translateObject"
    ]

    public var systemSkillIDs: [String] {
        get { normalizedSystemSkills(systemSkillActionIDs ?? []) }
        set {
            let ids = normalizedSystemSkills(newValue)
            systemSkillActionIDs = ids.isEmpty ? nil : ids
        }
    }

    public func supportsSystemSkill(_ id: String) -> Bool {
        if ActionCatalog.builtInByID[id] != nil {
            // An imported custom action must not shadow a built-in title.
            return customActions[id] == nil && Self.systemSkillBuiltIns.contains(id)
        }
        guard !id.isEmpty, !id.hasPrefix("kbd-"), BrowserTool(id: id) == nil,
              let action = customActions[id], action.id == id,
              !action.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let target = action.target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, target.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        switch action.type {
        case .shortcut: return false
        case .openApp: return !target.contains("/")
        case .appleShortcut: return !target.hasPrefix("-")
        case .openURL:
            guard let url = URL(string: target), let scheme = url.scheme?.lowercased(),
                  let host = url.host, !host.isEmpty else { return false }
            return scheme == "https" || scheme == "http"
        }
    }

    private func normalizedSystemSkills(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted && supportsSystemSkill($0) }
    }

    public var sharedTools: [String] {
        get { sharedToolIDs.map(normalizedSharedTools) ?? ActionCatalog.dailyToolIDs }
        set {
            let tools = normalizedSharedTools(newValue)
            sharedToolIDs = tools == ActionCatalog.dailyToolIDs ? nil : tools
        }
    }

    private func normalizedSharedTools(_ ids: [String]) -> [String] {
        let valid = ids.filter { id in
            ActionCatalog.sharedToolChoices.contains(id) ||
                (ActionCatalog.builtInByID[id] == nil && !id.hasPrefix("kbd-") && customActions[id]?.type == .appleShortcut)
        }
        var seen = Set<String>()
        return Array(valid.filter { seen.insert($0).inserted }.prefix(ActionCatalog.dailyToolIDs.count))
    }

    public var preferences: MacMousePreferences
    public var rules: [AppRule]
    public var customActions: [String: CustomAction]
    public var renamePreset: RenamePreset

    public init(
        schemaVersion: Int = currentSchemaVersion,
        keys: [MouseButtonID: KeyBinding],
        menu: [FinderScene: [FinderMenuEntry]],
        wheels: [PanelContext: [String]],
        preferences: MacMousePreferences,
        rules: [AppRule],
        customActions: [String: CustomAction],
        renamePreset: RenamePreset = RenamePreset()
    ) {
        self.schemaVersion = schemaVersion
        self.keys = keys
        self.menu = menu
        self.wheels = wheels
        self.preferences = preferences
        self.rules = rules
        self.customActions = customActions
        self.renamePreset = renamePreset
    }

    public static let defaultSampleFiles: [String] = [
        "IMG_8392.png", "IMG_8393.png", "IMG_8394.png", "IMG_8395.png"
    ]

    public static var `default`: MacMouseConfiguration {
        MacMouseConfiguration(
            keys: [
                .left: KeyBinding(click: "native"),
                .right: KeyBinding(click: "native", hold: "region"),
                .middle: KeyBinding(click: "native", hold: "panel", drag: "spaces"),
                .front: KeyBinding(click: "forward", drag: "none"),
                .back: KeyBinding(click: "back", drag: "none")
            ],
            menu: [
                .space: ["new", "clipboard", "saveClipboard", "path", "favorites", "terminal"].map { FinderMenuEntry(id: $0) },
                .file: ["path", "filename", "app", "addToBasket", "moveTo", "copyTo"].map { FinderMenuEntry(id: $0) },
                .folder: ["path", "filename", "terminal", "addToBasket", "moveTo", "copyTo"].map { FinderMenuEntry(id: $0) },
                .many: ["path", "filename", "rename", "addToBasket", "moveTo", "copyTo"].map { FinderMenuEntry(id: $0) }
            ],
            wheels: [
                .finder: ["new", "rename", "app", "filename", "commands", "favorites", "terminal", "path"],
                .browser: ["newtab", "closeTab", "forward", "url", "screen", "refresh", "back", "restoreTab"],
                .global: ["screen", "paste", "forward", "close", "desk", "undo", "back", "copy"]
            ],
            preferences: MacMousePreferences(),
            rules: [
                AppRule(id: "rule-finder", name: "访达", bundleIdentifier: "com.apple.finder"),
                AppRule(id: "rule-safari", name: "Safari 浏览器", bundleIdentifier: "com.apple.Safari"),
                AppRule(id: "rule-chrome", name: "Google Chrome", bundleIdentifier: "com.google.Chrome")
            ],
            customActions: [:],
            renamePreset: RenamePreset()
        )
    }

    /// Normalize exports from configurable button versions at the storage and event-tap boundaries.
    /// Keep hold-then-up independent from obsolete vertical drags and side-button holds.
    public func applyingMousePolicy() -> Self {
        var result = self
        result.preferences.finish = .moon
        result.preferences.holdDelayMs = min(800, max(200, preferences.holdDelayMs))
        result.preferences.trackpadHoldDelayMs = min(800, max(200, preferences.trackpadHoldDelayMs))
        if ![5, 8, 12].contains(preferences.rightDragThreshold) { result.preferences.rightDragThreshold = 5 }
        result.keys = Self.default.keys
        let middle = binding(for: .middle)
        result.keys[.middle]?.desktopSpeed = middle.desktopSpeed
        if middle.drag == "spaces" {
            func valid(_ id: String) -> Bool { id == "none" || supportsPanelAction(id) }
            if middle.click == "native" || valid(middle.click) { result.keys[.middle]?.click = middle.click }
            if middle.hold == "panel" || valid(middle.hold) { result.keys[.middle]?.hold = middle.hold }
            if valid(middle.holdUp) { result.keys[.middle]?.holdUp = middle.holdUp }
            if valid(middle.left) { result.keys[.middle]?.left = middle.left }
            if valid(middle.right) { result.keys[.middle]?.right = middle.right }
        }
        for side in [MouseButtonID.front, .back] {
            let click = binding(for: side).click
            if !click.hasPrefix("kbd-"), customActions[click]?.type != .shortcut,
               !["panel", "region", "spaces", "pan", "dirs"].contains(click) {
                result.keys[side]?.click = click
            }
        }
        return result
    }

    public func binding(for button: MouseButtonID) -> KeyBinding {
        keys[button] ?? MacMouseConfiguration.default.keys[button] ?? KeyBinding(click: "native")
    }

    public func menuEntries(for scene: FinderScene) -> [FinderMenuEntry] {
        menu[scene] ?? []
    }

    public func wheelSlots(for context: PanelContext) -> [String] {
        let slots = wheels[context] ?? MacMouseConfiguration.default.wheels[context] ?? Array(repeating: "none", count: 8)
        if slots.count == 8 { return slots }
        return Array(slots.prefix(8)) + Array(repeating: "none", count: max(0, 8 - slots.count))
    }

    private func supportsPanelAction(_ id: String) -> Bool {
        if ["none", "native", "panel", "spaces", "dirs", "region", "pan"].contains(id) { return false }
        if id.hasPrefix("kbd-") || customActions[id]?.type == .shortcut { return false }
        return ActionCatalog.builtInByID[id] != nil || customActions[id] != nil
    }

    public func panelOptions(for context: PanelContext) -> PanelOptions {
        normalizedPanelOptions(panelOverrides?[context] ?? PanelOptions())
    }

    private func normalizedPanelOptions(_ input: PanelOptions) -> PanelOptions {
        var options = input
        options.hiddenSlots = options.hiddenSlots.filter { (0..<8).contains($0) }
        var seen = Set<String>()
        options.tools = Array(options.tools.filter { supportsPanelAction($0) && seen.insert($0).inserted }
            .prefix(PanelLayout.maxWheelTools))
        return options
    }

    public func panelLayout(for context: PanelContext) -> PanelLayout {
        if !usesAppPanels {
            let slots = sharedTools
            let mouseTools = slots.isEmpty ? [] : ActionCatalog.pointerTools.filter { !slots.contains($0) }
            return PanelLayout(slots: slots, tools: mouseTools + (context == .browser ? browserRow : []), sharedWheel: true)
        }
        let options = panelOptions(for: context)
        let visible: [String] = wheelSlots(for: context).enumerated().map { index, id in
            options.showWheel && !options.hiddenSlots.contains(index) && supportsPanelAction(id) ? id : "none"
        }
        return PanelLayout(slots: visible, tools: options.showTools ? options.tools : [])
    }

    /// A physical middle hold can substitute the top sector at presentation
    /// time. Keep the saved wheel and three-finger panel independent.
    public func middleHoldLayout(for context: PanelContext) -> PanelLayout {
        let layout = panelLayout(for: context)
        let middle = binding(for: .middle)
        guard layout.hasWheel, middle.hold == "panel", supportsPanelAction(middle.holdUp) else { return layout }
        var slots = layout.slots
        slots[0] = middle.holdUp
        let tools = usesAppPanels ? layout.tools : ActionCatalog.pointerTools.filter { !slots.contains($0) } + (context == .browser ? browserRow : [])
        return PanelLayout(slots: slots, tools: tools, sharedWheel: !usesAppPanels)
    }

    public mutating func editPanel(_ context: PanelContext, _ change: (inout PanelOptions) -> Void) {
        var options = panelOptions(for: context)
        change(&options)
        let normalized = normalizedPanelOptions(options)
        var overrides = panelOverrides ?? [:]
        overrides[context] = normalized == PanelOptions() ? nil : normalized
        panelOverrides = overrides.isEmpty ? nil : overrides
    }

    public mutating func setPanelTools(_ tools: [String], for context: PanelContext) {
        editPanel(context) { $0.tools = tools }
    }

    public mutating func assignPanelAction(_ id: String, to slot: Int, for context: PanelContext) {
        guard (0..<8).contains(slot), id == "none" || supportsPanelAction(id) else { return }
        var slots = wheelSlots(for: context)
        slots[slot] = id
        wheels[context] = slots
        editPanel(context) {
            $0.hiddenSlots.remove(slot)
            if id != "none" { $0.showWheel = true }
        }
    }

    public mutating func swapPanelSlots(_ first: Int, _ second: Int, for context: PanelContext) {
        guard (0..<8).contains(first), (0..<8).contains(second), first != second else { return }
        var slots = wheelSlots(for: context)
        slots.swapAt(first, second)
        wheels[context] = slots
        editPanel(context) {
            let a = $0.hiddenSlots.remove(first) != nil
            let b = $0.hiddenSlots.remove(second) != nil
            if a { $0.hiddenSlots.insert(second) }
            if b { $0.hiddenSlots.insert(first) }
        }
    }

    public mutating func resetPanel(_ context: PanelContext) {
        wheels[context] = Self.default.wheelSlots(for: context)
        editPanel(context) { $0 = PanelOptions() }
    }

    public mutating func copyPanel(from source: PanelContext, to target: PanelContext) {
        let options = panelOptions(for: source)
        wheels[target] = wheelSlots(for: source)
        editPanel(target) { $0 = options }
    }

    public var panelTriggerButton: MouseButtonID? {
        MouseButtonID.allCases.first { binding(for: $0).hold == "panel" }
    }

    public mutating func swapSideButtons() {
        let frontBinding = binding(for: .front)
        let backBinding = binding(for: .back)
        keys[.front] = backBinding
        keys[.back] = frontBinding
    }

    public mutating func removeCustomAction(id: String) {
        if sharedToolIDs?.contains(id) == true { sharedTools.removeAll { $0 == id } }
        if systemSkillActionIDs?.contains(id) == true { systemSkillIDs.removeAll { $0 == id } }
        customActions.removeValue(forKey: id)
        for button in MouseButtonID.allCases {
            var b = binding(for: button)
            if b.click == id { b.click = "none" }
            if b.hold == id { b.hold = "none" }
            if b.holdUp == id { b.holdUp = "none" }
            if b.drag == id { b.drag = "none" }
            if b.left == id { b.left = "none" }
            if b.right == id { b.right = "none" }
            if b.up == id { b.up = "none" }
            if b.down == id { b.down = "none" }
            keys[button] = b
        }
        for scene in FinderScene.allCases {
            menu[scene] = (menu[scene] ?? []).filter { $0.id != id }
        }
        for context in PanelContext.allCases {
            wheels[context] = wheelSlots(for: context).map { $0 == id ? "none" : $0 }
            if panelOverrides?[context]?.tools.contains(id) == true {
                editPanel(context) { $0.tools.removeAll { $0 == id } }
            }
        }
    }

    public func resolveRule(bundleIdentifier: String?, appName: String?) -> AppRule? {
        if let bundleID = bundleIdentifier?.lowercased(), !bundleID.isEmpty {
            if let matched = rules.first(where: { $0.bundleIdentifier?.lowercased() == bundleID }) {
                return matched
            }
        }
        guard let name = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        // An identifier-bound rule must never leak into a different app with a similar name.
        return rules.first { ($0.bundleIdentifier ?? "").isEmpty && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }
}

public enum FinderMenuAvailability {
    private static let textExtensions: Set<String> = ["md", "json", "txt", "csv", "log", "yaml", "yml", "xml", "swift"]

    /// Built-in actions supported end-to-end by FinderSync + Host confirmation UI.
    public static let supportedFinderBuiltInActionIDs: [String] = [
        "new", "md", "text", "createFolder", "path", "filename", "stem", "content", "rename", "terminal", "app"
    ] + FinderFileAction.allCases.map(\.rawValue)

    public static func isSupportedInFinderMenu(
        actionID: String,
        customActions: [String: CustomAction]
    ) -> Bool {
        if let action = customActions[actionID] {
            return action.type != .shortcut && !actionID.hasPrefix("kbd-")
        }
        return FinderActionHandoffPayload.allowedHandoffActionIDs.contains(actionID)
    }

    public static func assignableFinderMenuActionIDs(
        customActions: [String: CustomAction]
    ) -> [String] {
        let customIDs = customActions.keys.filter { !($0.hasPrefix("kbd-")) && customActions[$0]?.type != .shortcut }.sorted()
        return customIDs + supportedFinderBuiltInActionIDs
    }

    public static func isAvailable(
        actionID: String,
        in scene: FinderScene,
        fileNames: [String]
    ) -> Bool {
        if let action = FinderFileAction(rawValue: actionID) {
            return action.supports(scene: scene.rawValue)
        }
        if actionID == "rename" {
            return scene == .many && fileNames.count > 1
        }
        if ["stem", "filename", "app"].contains(actionID) {
            return scene != .space
        }
        if actionID == "content" {
            guard scene == .file, let first = fileNames.first else { return false }
            let ext = (first as NSString).pathExtension.lowercased()
            return textExtensions.contains(ext)
        }
        if ["new", "md", "text", "createFolder"].contains(actionID) {
            return scene == .space || scene == .folder
        }
        return true
    }

    public static func inferScene(urls: [URL], fileManager: FileManager = .default) -> FinderScene {
        if urls.isEmpty { return .space }
        if urls.count > 1 { return .many }
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: urls[0].path, isDirectory: &isDirectory), isDirectory.boolValue {
            return .folder
        }
        return .file
    }
}
