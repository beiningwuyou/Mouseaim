import AppKit
import MacMouseCore

/// Tracking the menu in place preserves the selected text in the originating application.
@MainActor
final class QuickSkillMenu: NSObject {
    private var result: UUID?
    private var customize = false
    private var tracking = false

    func present(_ workspace: AIWorkspace, origin: QuickActionOrigin?) {
        guard !tracking else { return }
        tracking = true
        defer {
            tracking = false
            result = nil
            customize = false
        }
        let menu = NSMenu(title: "快捷 Skill")
        menu.autoenablesItems = false
        for skill in workspace.quickSkills {
            let item = menu.addItem(withTitle: skill.name, action: #selector(pick(_:)), keyEquivalent: "")
            item.representedObject = skill.id
            item.target = self
            item.image = NSImage(systemSymbolName: skill.symbol, accessibilityDescription: nil)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let settings = menu.addItem(withTitle: "自定义 Skill…", action: #selector(configure), keyEquivalent: "")
        settings.target = self
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        if customize {
            workspace.openSettings?(.skills)
        } else if let result, origin?.isCurrent != false {
            workspace.runQuickSkill(result)
        }
    }

    @objc private func pick(_ item: NSMenuItem) { result = item.representedObject as? UUID }
    @objc private func configure() { customize = true }
}
