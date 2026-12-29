import Foundation
import MacMouseCore
import SwiftUI

struct SettingsLocation: Codable {
    static let key = "settings.location"
    let section: SettingsSection
    let button: MouseButtonID
    let scene: FinderScene
    let context: PanelContext
    private(set) var slot: Int

    static func load(from defaults: UserDefaults?, fallback: SettingsSection) -> Self {
        guard let data = defaults?.data(forKey: key),
              var location = try? JSONDecoder().decode(Self.self, from: data) else {
            return Self(section: fallback, button: .middle, scene: .many, context: .finder, slot: 7)
        }
        if !(0..<8).contains(location.slot) { location.slot = 7 }
        return location
    }
}

extension AppState {
    var canUndoBinding: Bool { previousBindings != nil }

    public func preference<T>(_ path: WritableKeyPath<MacMousePreferences, T>) -> Binding<T> {
        Binding(get: { self.config.preferences[keyPath: path] }, set: { value in
            self.config.preferences[keyPath: path] = value
            self.persistConfig()
        })
    }

    func saveLocation() {
        guard let navigationDefaults else { return }
        let location = SettingsLocation(section: selectedSection, button: selectedButton, scene: selectedScene,
                                        context: selectedContext, slot: selectedSlot)
        if let data = try? JSONEncoder().encode(location) {
            navigationDefaults.set(data, forKey: SettingsLocation.key)
        }
    }

    public func selectSection(_ section: SettingsSection) {
        selectedSection = section
    }

    public func persistConfig(toast: String? = nil, undoableBinding: Bool = false) {
        config = config.applyingMousePolicy()
        do {
            try configStore.save(config)
        } catch {
            handleSaveFailure()
            return
        }

        saveFailed = false
        let oldKeys = savedConfig.keys
        savedConfig = config
        if !config.preferences.enabled { mousePaused = false }
        if monitorRuntime { servicesProvider.publishMenuSnapshot(from: config) }
        applyMouseSettings(config)
        syncQuickTools()
        onStatusChanged?()
        let bindingChanged = oldKeys != config.keys
        if let toast {
            showToast(toast, undoBindings: bindingChanged && undoableBinding ? oldKeys : nil)
        } else if bindingChanged {
            previousBindings = nil
        }
    }

    private func handleSaveFailure() {
        if !config.preferences.enabled || !config.preferences.clipboardHistoryEnabled {
            clipboardHistory.setEnabled(false)
        }
        if !config.preferences.enabled {
            eventTapController.updateConfiguration(config)
            syncQuickTools()
        } else if !config.preferences.trackpadPanelEnabled && savedConfig.preferences.trackpadPanelEnabled {
            var effective = savedConfig
            effective.preferences.trackpadPanelEnabled = false
            applyMouseSettings(effective)
        }
        toastDismissTask?.cancel()
        toastMessage = nil
        saveFailed = true
        previousBindings = nil
    }

    func undoBindingChange() {
        guard let previousBindings else { return }
        config.keys = previousBindings
        persistConfig()
        if !saveFailed { showToast("已撤销按键更改") }
    }

    public func showToast(_ message: String, undoBindings: [MouseButtonID: KeyBinding]? = nil) {
        toastDismissTask?.cancel()
        previousBindings = undoBindings
        toastMessage = message
        let duration = canUndoBinding ? 6.0 : 2.6
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.previousBindings = nil
            self?.toastMessage = nil
        }
    }

    func toggleMousePause() {
        guard config.preferences.enabled else { toggleEnabled(); return }
        mousePaused.toggle()
        applyMouseSettings(config)
        onStatusChanged?()
        showToast(mousePaused ? "已暂停鼠标与触控板增强，其他工具继续运行" : enhancementSummary)
    }

    func requestGlobalToggle() {
        if config.preferences.enabled { confirmingPause = true }
        else { toggleEnabled() }
    }

    public func toggleEnabled() {
        config.preferences.enabled.toggle()
        persistConfig(toast: config.preferences.enabled ? "已恢复 Mouseaim 增强" : "已暂停全部增强")
    }

    public func swapSideButtons() {
        config.swapSideButtons()
        persistConfig(toast: "已互换前侧键与后侧键配置", undoableBinding: true)
    }

    public func resetCurrentSection() {
        let defaults = MacMouseConfiguration.default
        switch selectedSection {
        case .keys:
            config.keys[selectedButton] = defaults.binding(for: selectedButton)
            if selectedButton == .right {
                config.preferences.doubleRightClickToCollect = defaults.preferences.doubleRightClickToCollect
                config.preferences.rightHoldCaptureEnabled = defaults.preferences.rightHoldCaptureEnabled
                config.preferences.rightDragThreshold = defaults.preferences.rightDragThreshold
            }
        case .menu:
            config.menu[selectedScene] = defaults.menuEntries(for: selectedScene)
        case .panel:
            if config.usesAppPanels {
                config.resetPanel(selectedContext)
            } else {
                config.sharedTools = ActionCatalog.dailyToolIDs
                config.browserTools = nil
                config.browserShortcuts = nil
            }
        case .scroll:
            config.preferences.smoothScroll = defaults.preferences.smoothScroll
            config.preferences.scrollSpeed = defaults.preferences.scrollSpeed
            config.preferences.scrollInertia = defaults.preferences.scrollInertia
            config.preferences.reverseScroll = defaults.preferences.reverseScroll
        default:
            break
        }
        let resetKey = selectedSection == .keys
        let message = resetKey ? "已恢复\(selectedButton.title)的默认设置" : "已恢复当前分区默认设置"
        persistConfig(toast: message, undoableBinding: resetKey)
    }

    public func resetAllSettings() {
        config = .default
        selectedButton = .back
        selectedScene = .many
        selectedContext = .finder
        selectedSlot = 7
        sampleFiles = MacMouseConfiguration.defaultSampleFiles
        undoSampleFiles = nil
        persistConfig(toast: "已还原全部默认设置")
    }
}
