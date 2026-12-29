import AppKit
@preconcurrency import ApplicationServices
import MacMouseCore

/// Use actual menu items. Never infer an action from a key equivalent, or
/// traverse the document/web page looking for a similarly named button.
enum NativeMenuAction {
    private static let edit = ["Edit", "编辑", "編輯"]
    private static let file = ["File", "文件", "档案", "檔案"]
    private static let view = ["View", "显示", "查看", "顯示方式", "顯示", "檢視"]
    private static let history = ["History", "历史记录", "历史", "歷史記錄", "瀏覽記錄"]
    private static let commands: [String: (menus: [String], items: [String])] = [
        "paste": (edit, ["Paste", "粘贴", "黏贴", "貼上", "粘贴项目", "Paste Item"]),
        "copy": (edit, ["Copy", "拷贝", "复制", "拷貝", "複製"]),
        "cut": (edit, ["Cut", "剪切", "剪下"]),
        "all": (edit, ["Select All", "全选", "全選"]),
        "undo": (edit, ["Undo", "撤销", "撤消", "還原"]),
        "save": (file, ["Save", "存储", "保存", "儲存"]),
        "close": (file + ["Window", "窗口", "視窗"], ["Close Window", "关闭窗口", "關閉視窗", "Close", "关闭", "關閉"]),
        "closeTab": (file + ["Tab", "标签页", "分頁"], ["Close Tab", "关闭标签页", "关闭标签", "關閉分頁", "Close"]),
        "newtab": (file, ["New Tab", "新建标签页", "新建标签", "新增分頁"]),
        "restoreTab": (history + file + ["Tab", "标签页", "分頁"], ["Reopen Closed Tab", "Reopen Last Closed Tab",
            "重新打开关闭的标签页", "重新打开上次关闭的标签页", "重新打开已关闭的标签页", "重新開啟關閉的分頁"]),
        "back": (history + ["Go", "前往", "转到", "导航", "Navigate"], ["Back", "后退", "返回", "上一页", "上一頁"]),
        "forward": (history + ["Go", "前往", "转到", "导航", "Navigate"], ["Forward", "前进", "前進", "下一页", "下一頁"]),
        "refresh": (view, ["Reload", "Reload Page", "Reload This Page", "重新载入", "重新加载", "重新加载此页", "重新载入页面", "重新載入頁面", "刷新"]),
        "zoom": (view, ["Zoom In", "放大", "放大页面", "放大網頁"]),
        "url": (edit + file + ["Tab", "标签页", "分頁"], ["Copy URL", "Copy Link to Page", "复制网址", "复制页面链接", "拷贝网页链接"])
    ]

    static func matches(_ id: String, menu: String, item: String) -> Bool {
        guard let command = commands[id], command.menus.contains(menu) else { return false }
        let title = item.trimmingCharacters(in: .whitespacesAndNewlines)
        if command.items.contains(title) { return true }
        if id == "undo" { return command.items.contains { title.hasPrefix($0 + " ") || title.hasPrefix($0 + "“") } }
        // Finder includes the selection name in its Copy command.
        if id == "copy" { return command.items.contains { title.hasPrefix($0 + " “") || title.hasPrefix($0 + "“") } }
        return false
    }

    private static func value(_ object: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(object, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    private static func element(_ object: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let item = value(object, attribute), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        return (item as! AXUIElement)
    }

    private static func children(_ object: AXUIElement) -> [AXUIElement] {
        value(object, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    @MainActor
    static func invoke(_ id: String, pid: pid_t, validate: () -> Bool = { true }) -> Bool {
        guard let cmd = commands[id], NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        // A synchronous accessibility request to our own main thread would deadlock.
        if pid == getpid() {
            let selector: Selector? = switch id {
            case "paste": #selector(NSText.paste(_:))
            case "cut": #selector(NSText.cut(_:))
            case "copy": #selector(NSText.copy(_:))
            case "all": #selector(NSText.selectAll(_:))
            case "undo": Selector(("undo:"))
            case "close": #selector(NSWindow.performClose(_:))
            default: nil
            }
            guard let selector, validate() else { return false }
            return NSApp.sendAction(selector, to: nil, from: nil)
        }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let bar = element(app, kAXMenuBarAttribute) else { return false }
        let window = element(app, kAXFocusedWindowAttribute)
        func current() -> Bool {
            if let window {
                guard let focused = element(app, kAXFocusedWindowAttribute), CFEqual(window, focused) else { return false }
            }
            return NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && validate()
        }
        if id == "url" {
            guard BrowserFamily.match(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier) != nil else { return false }
            if let window, let text = value(window, kAXDocumentAttribute) as? String, let url = URL(string: text),
               let scheme = url.scheme, ["http","https"].contains(scheme.lowercased()), url.host != nil,
               url.user == nil, url.password == nil, current() {
                NSPasteboard.general.clearContents()
                return NSPasteboard.general.setString(text, forType: .string)
            }
        }
        for heading in children(bar) {
            guard let name = value(heading, kAXTitleAttribute) as? String, cmd.menus.contains(name) else { continue }
            let matches = children(heading).flatMap(children).filter { item in
                guard let title = value(item, kAXTitleAttribute) as? String,
                      Self.matches(id, menu: name, item: title) else { return false }
                return value(item, kAXEnabledAttribute) as? Bool == true
            }
            guard matches.count < 2 else { return false }
            if let target = matches.first {
                guard current() else { return false }
                return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
            }
        }
        return false
    }
}
