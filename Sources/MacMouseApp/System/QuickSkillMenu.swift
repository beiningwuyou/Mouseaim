import AppKit
import MacMouseCore

/// Track in place so the originating editor keeps its selection until the menu closes.
@MainActor
final class QuickSkillMenu: NSObject {
    enum Choice {
        case skill(AISkill), system(String), aiPanel, customize
    }
    private var result: Choice?
    private var tracking = false

    func present(settings: AISettings, config: MacMouseConfiguration, localOnly: Bool) -> Choice? {
        guard !tracking else { return nil }
        tracking = true
        defer {
            tracking = false
            result = nil
        }
        let finder = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
        let menu = makeMenu(settings: settings, config: config, localOnly: localOnly, finder: finder)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        return result
    }

    func makeMenu(settings: AISettings, config: MacMouseConfiguration, localOnly: Bool, finder: Bool = false) -> NSMenu {
        let menu = NSMenu(title: localOnly ? "本机处理" : "快捷 Skill")
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ choice: Choice) {
            let item = menu.addItem(withTitle: title, action: #selector(pick(_:)), keyEquivalent: "")
            item.representedObject = choice
            item.target = self
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
        func section(_ name: String) {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            menu.addItem(.sectionHeader(title: name))
        }
        if !localOnly {
            add("AI 面板…", "sparkles", .aiPanel)
        }
        let local = settings.quickSkills.filter(\.isLocal)
        if !local.isEmpty {
            section("本机处理")
            for skill in local { add(skill.name, skill.symbol, .skill(skill)) }
        }
        if !localOnly {
            let prompts = settings.quickSkills.filter { !$0.isLocal }
            if !prompts.isEmpty {
                let files = finder && prompts.contains(where: { $0.input == .selection })
                section(files ? "AI 提示词 · 发送选文或所选文件正文" : "AI 提示词")
                for skill in prompts { add(skill.name, skill.symbol, .skill(skill)) }
            }
            if !config.systemSkillIDs.isEmpty {
                section("系统操作")
                for id in config.systemSkillIDs {
                    let descriptor = ActionCatalog.descriptor(for: id, customActions: config.customActions)
                    add(descriptor.title, descriptor.symbolName, .system(id))
                }
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        add("自定义 Skill…", "slider.horizontal.3", .customize)
        return menu
    }

    @objc private func pick(_ item: NSMenuItem) { result = item.representedObject as? Choice }
}
