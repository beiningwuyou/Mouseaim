import AppKit
import Combine
import FinderSync
import Foundation
import MacMouseCore
import ServiceManagement

extension AppState {
    public var isAccessibilityTrusted: Bool { mouseAccess == .global }
    public var launchAtLoginStatus: SMAppService.Status { loginItem.status }
    public var launchAtLoginStatusLabel: String { loginItem.label }

    public var primaryDevice: DetectedMouseDevice? {
        DeviceRegistry.preferredDevice(from: detectedDevices)
    }

    public var deviceGateDecision: DeviceTapGateDecision {
        DeviceRegistry.evaluateTapGate(devices: detectedDevices, scope: config.preferences.deviceScope)
    }

    var enhancementSummary: String {
        if !config.preferences.enabled { return "全部增强已暂停" }
        if mousePaused { return "鼠标与触控板已暂停" }
        if case .deviceDisconnected = eventTapStatus {
            if eventTapController.secondaryClickIsLive { return "触控板手势已开启" }
            if eventTapController.trackpadIsLive { return "三指面板已开启" }
        }
        return eventTapStatus.summary
    }

    var finderExtensionSummary: String {
        guard finderSyncBundlePresent else { return "缺少扩展" }
        guard isFinderSyncEnabled else { return "未启用" }
        guard config.preferences.enabled else { return "菜单已暂停" }
        if reconnectingFinderSync { return "正在连接" }
        switch finderSyncStatus {
        case .offline: return "已启用，尚未连接"
        case .ready: return "已连接"
        case .serving: return "已提供右键菜单"
        case .snapshotUnavailable: return "菜单设置未同步"
        }
    }

    var canReconnectFinder: Bool {
        finderSyncBundlePresent && isFinderSyncEnabled && config.preferences.enabled
    }

    var finderNeedsReconnect: Bool {
        canReconnectFinder && (finderSyncStatus == .offline || finderSyncStatus == .snapshotUnavailable)
    }

    func wireRuntime() {
        finderSyncBundlePresent = Self.detectEmbeddedFinderSyncBundle()
        isFinderSyncEnabled = FIFinderSyncController.isExtensionEnabled
        loginItem = LoginItemState(status: SMAppService.mainApp.status)

        hidMonitor.onDevicesChanged = { [weak self] devices in
            guard let self else { return }
            self.detectedDevices = devices
            self.eventTapController.updateConnectedDevices(devices)
            self.onStatusChanged?()
        }
        eventTapController.onAccessChanged = { [weak self] access in
            self?.mouseAccess = access
            if access == .global {
                self?.requestedAccess = false
                self?.runtimeTasks.triedFinderRecovery = false
            }
            self?.onStatusChanged?()
        }
        eventTapController.onStatusChanged = { [weak self] status in
            guard let self else { return }
            self.eventTapStatus = status
            self.onStatusChanged?()
        }
    }

    func applyMouseSettings(_ configuration: MacMouseConfiguration) {
        var effective = configuration
        if mousePaused { effective.preferences.enabled = false }
        eventTapController.updateConfiguration(effective)
    }

    func startRuntimeMonitoring() {
        refreshRuntime()
        hidMonitor.startMonitoring()
        if monitorRuntime {
            watchForPermissionChange(fastChecks: 0)
            let workspace = NSWorkspace.shared
            rememberExternalApp(workspace.frontmostApplication)
            workspace.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
                .receive(on: RunLoop.main)
                .sink { [weak self] note in
                    self?.rememberExternalApp(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                }.store(in: &runtimeTasks.observers)
            for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
                workspace.notificationCenter.publisher(for: name)
                    .receive(on: RunLoop.main)
                    .sink { [weak self] _ in
                        guard let self, self.monitorRuntime else { return }
                        self.refreshPermissionsAndDevices()
                        self.eventTapController.reconcileTapLifecycle(forceMaskRebuild: true)
                        self.watchForPermissionChange(fastChecks: 5)
                    }.store(in: &runtimeTasks.observers)
            }
        }
    }

    private func rememberExternalApp(_ app: NSRunningApplication?) {
        guard let app, app.activationPolicy == .regular, !app.isTerminated,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        lastExternalApp = app
    }

    public func refreshPermissionsAndDevices() {
        finderSyncBundlePresent = Self.detectEmbeddedFinderSyncBundle()
        refreshLoginItem()
        hidMonitor.scanNow()
        refreshRuntime()
    }

    func requestScreenCapture() {
        guard !CGPreflightScreenCaptureAccess() else { refreshRuntime(); return }
        if requestedScreenCapture {
            openPrivacySettings(anchor: "Privacy_ScreenCapture")
            return
        }
        requestedScreenCapture = true
        _ = CGRequestScreenCaptureAccess()
        refreshRuntime()
        watchForPermissionChange()
    }

    func refreshRuntime() {
        guard monitorRuntime else { return }
        let allowed = CGPreflightScreenCaptureAccess()
        if allowed != screenCaptureAllowed {
            screenCaptureAllowed = allowed
            eventTapController.hasScreenAccess = allowed
            if allowed {
                requestedScreenCapture = false
                runtimeTasks.triedFinderRecovery = false
            } else {
                eventTapController.regionCapture.cancel()
                recorder.stop()
            }
        }
        refreshFinderSync()
    }

    private func refreshFinderSync() {
        let enabled = FIFinderSyncController.isExtensionEnabled
        let status = enabled ? servicesProvider.finderSyncStatus() : .offline
        if enabled != isFinderSyncEnabled || status != finderSyncStatus {
            isFinderSyncEnabled = enabled
            finderSyncStatus = status
            onStatusChanged?()
        }
        guard finderNeedsReconnect else {
            runtimeTasks.triedFinderRecovery = false
            return
        }
        guard !runtimeTasks.triedFinderRecovery, runtimeTasks.finderRecovery == nil else { return }
        runtimeTasks.finderRecovery = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self else { return }
            self.refreshRuntime()
            self.runtimeTasks.finderRecovery = nil
            if self.finderNeedsReconnect { self.startFinderRecovery(manual: false) }
        }
    }

    func reconnectFinderSync() {
        startFinderRecovery(manual: true)
    }

    private func startFinderRecovery(manual: Bool) {
        guard monitorRuntime, canReconnectFinder, !reconnectingFinderSync else { return }
        runtimeTasks.finderRecovery?.cancel()
        runtimeTasks.triedFinderRecovery = true
        reconnectingFinderSync = true
        servicesProvider.publishMenuSnapshot(from: config)
        onStatusChanged?()
        runtimeTasks.finderRecovery = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.servicesProvider.reconnectFinderSync()
                if manual { self.showToast("访达已连接。请重新右键点按。") }
            } catch {
                if manual { self.showToast(error.localizedDescription) }
            }
            self.reconnectingFinderSync = false
            self.runtimeTasks.finderRecovery = nil
            self.refreshRuntime()
            self.onStatusChanged?()
        }
    }

    public func refreshWithFeedback() {
        refreshPermissionsAndDevices()
        showToast("辅助功能\(mouseAccess.label) · \(enhancementSummary)")
    }

    public func requestMouseAccess() {
        eventTapController.reconcileTapLifecycle()
        guard mouseAccess == .missing, !requestedAccess else { return }
        requestedAccess = true
        // The system prompt completes asynchronously. Its immediate return is not a denial.
        _ = EventTapController.access(prompt: true)
        watchForPermissionChange()
    }

    private func watchForPermissionChange(fastChecks: Int = 60) {
        runtimeTasks.permissionWatch?.cancel()
        runtimeTasks.permissionWatch = Task { @MainActor [weak self] in
            var remaining = fastChecks
            while !Task.isCancelled {
                let idleSeconds = self?.isAccessibilityTrusted == true && !NSApp.isActive ? 15 : 5
                let delay = Duration.seconds(remaining > 0 ? 1 : idleSeconds)
                do { try await Task.sleep(for: delay, tolerance: .milliseconds(200)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                let lostListener = self.eventTapController.needsListenerRecovery
                let retryTap = self.eventTapStatus == .tapUnavailable && remaining > 0 && remaining.isMultiple(of: 5)
                if EventTapController.access() != self.mouseAccess || lostListener || retryTap {
                    self.eventTapController.reconcileTapLifecycle()
                }
                self.refreshRuntime()
                let settled = self.isAccessibilityTrusted
                    && self.eventTapStatus != .tapUnavailable && !self.requestedScreenCapture
                remaining = settled ? 0 : max(0, remaining - 1)
            }
        }
    }

    func refreshLoginItem() {
        let current = LoginItemState(status: SMAppService.mainApp.status)
        if current != loginItem { loginItem = current }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        guard !updatingLoginItem else { return }
        updatingLoginItem = true
        let service = SMAppService.mainApp
        loginItem = LoginItemState.request(enabled, readStatus: { service.status }) { requested in
            if requested { try service.register() }
            else { try service.unregister() }
        }
        // macOS can report a new status after registration returns.
        runtimeTasks.loginItemRecheck = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
            guard let self else { return }
            let status = SMAppService.mainApp.status
            if status != loginItem.status { loginItem = LoginItemState(status: status) }
            updatingLoginItem = false
            if status == .enabled || status == .notRegistered || status == .requiresApproval
                || (!enabled && status == .notFound && loginItem.failure == nil),
               config.preferences.launchAtLogin != loginItem.isEnabled {
                config.preferences.launchAtLogin = loginItem.isEnabled
                persistConfig()
            }
        }
    }

    var runningApplicationURL: URL {
        Bundle.main.bundleURL.resolvingSymlinksInPath()
    }

    func revealRunningApplication() {
        NSWorkspace.shared.activateFileViewerSelecting([runningApplicationURL])
    }

    public func openAccessibilitySystemSettings() {
        // On macOS 27.3 this anchor opens 系统与 App 保护覆盖. The similarly
        // named AccessibilityApps pane only lists designated assistive apps.
        openPrivacySettings(anchor: "Privacy_Accessibility")
    }

    func openInputMonitoringSettings() {
        openPrivacySettings(anchor: "Privacy_ListenEvent")
    }

    private func openPrivacySettings(anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)"),
              NSWorkspace.shared.open(url) else {
            showToast("无法打开系统设置，请手动前往「隐私与安全」。")
            return
        }
        watchForPermissionChange()
    }

    public func openExtensionSystemSettings() {
        FIFinderSyncController.showExtensionManagementInterface()
    }

    public func openLoginItemsSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public static func detectEmbeddedFinderSyncBundle() -> Bool {
        let plugInsURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/PlugIns/FinderSync.appex", isDirectory: true)
        return FileManager.default.fileExists(atPath: plugInsURL.path)
    }
}

@MainActor
final class RuntimeTasks {
    fileprivate var observers = Set<AnyCancellable>()
    fileprivate var permissionWatch: Task<Void, Never>?
    fileprivate var finderRecovery: Task<Void, Never>?
    fileprivate var triedFinderRecovery = false
    fileprivate var loginItemRecheck: Task<Void, Never>?

    func cancel() {
        observers.removeAll()
        permissionWatch?.cancel()
        finderRecovery?.cancel()
        loginItemRecheck?.cancel()
    }
}
