import AppKit
import FinderSync
import Foundation
import MacMouseCore
import ServiceManagement
import SwiftUI

@main
@MainActor
enum MacMouseEntry {
    static func main() {
        let args = CommandLine.arguments

        if args.contains("--self-check") {
            let exitCode = runSelfCheck()
            exit(exitCode)
        }

        if let idx = args.firstIndex(of: "--render-snapshots"), idx + 1 < args.count {
            let outputDir = URL(fileURLWithPath: args[idx + 1], isDirectory: true)
            let exitCode = renderOffscreenSnapshots(to: outputDir)
            exit(exitCode)
        }

        let noTap = args.contains("--no-tap")
        let backgroundMode = args.contains("--background")
        let app = NSApplication.shared
        // Start as an agent even before AppKit delivers the launch event. Login is
        // managed by SMAppService, so Resume must not launch a second copy.
        app.setActivationPolicy(.accessory)
        app.disableRelaunchOnLogin()

        let delegate = MacMouseAppDelegate(allowEventTap: !noTap, startInBackground: backgroundMode)
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
        }
    }

    /// Runs non-activating, zero-TCC, zero-EventTap, zero-SMAppService-mutation diagnostics and prints JSON report.
    private static func runSelfCheck() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let tempConfigDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macmouse-selfcheck-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempConfigDir) }

        let store = ConfigStore(baseDirectory: tempConfigDir.appendingPathComponent("config", isDirectory: true))
        let config = MacMouseConfiguration.default
        let saveOK: Bool = (try? store.save(config)) != nil
        let loaded = store.load()
        let devices = HIDDeviceMonitor.enumerateConnectedMice()
        let access = EventTapController.access()
        let finderSyncPresent = AppState.detectEmbeddedFinderSyncBundle()
        let finderSyncEnabled = FIFinderSyncController.isExtensionEnabled
        let loginItemStatus = SMAppService.mainApp.status
        let servicesCount = (Bundle.main.object(forInfoDictionaryKey: "NSServices") as? [[String: Any]])?.count ?? 0
        let iconFile = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String
        let iconExists: Bool = {
            guard let iconFile else { return false }
            let path = Bundle.main.bundleURL
                .appendingPathComponent("Contents/Resources/\(iconFile).icns").path
            return FileManager.default.fileExists(atPath: path)
        }()
        let gate = DeviceRegistry.evaluateTapGate(devices: devices, scope: loaded.preferences.deviceScope)

        let loginStatusName: String = {
            switch loginItemStatus {
            case .enabled: return "enabled"
            case .requiresApproval: return "requiresApproval"
            case .notRegistered: return "notRegistered"
            case .notFound: return "notFound"
            @unknown default: return "unknown"
            }
        }()

        let gateName: String = {
            switch gate {
            case .allow: return "allow"
            case .blockDisconnected: return "blockDisconnected"
            case .blockAmbiguousMultipleMice: return "blockAmbiguousMultipleMice"
            }
        }()

        let report: [String: Any] = [
            "ok": saveOK && loaded == config,
            "bundleIdentifier": Bundle.main.bundleIdentifier ?? "unbundled",
            "schemaVersion": loaded.schemaVersion,
            "sectionsCount": SettingsSection.allCases.count,
            "accessibilityTrusted": access == .global,
            "accessibilityScope": access.rawValue,
            "desktopSwipeEventReady": DesktopSwipeEvent.available,
            "eventTapCreated": false,
            "deviceGateDecision": gateName,
            "finderSyncBundlePresent": finderSyncPresent,
            "finderSyncExtensionEnabled": finderSyncEnabled,
            "launchAtLoginStatus": loginStatusName,
            "nsServicesRegisteredCount": servicesCount,
            "iconBundled": iconExists,
            "externalMouseCount": devices.count
        ]

        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            print(json)
            return (saveOK && loaded == config) ? 0 : 1
        }
        return 1
    }

    /// Renders native SwiftUI screens completely offscreen with activationPolicy = .prohibited
    /// (never steals focus, never shows foreground window, never creates CGEventTap).
    private static func renderOffscreenSnapshots(to outputDir: URL) -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: outputDir, withIntermediateDirectories: true)
        } catch {
            fputs("Failed to create snapshot dir: \(error)\n", stderr)
            return 1
        }

        let tempConfigDir = fm.temporaryDirectory.appendingPathComponent("macmouse-snap-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempConfigDir) }

        let store = ConfigStore(baseDirectory: tempConfigDir.appendingPathComponent("config", isDirectory: true))
        let suite = "local.macmouse.snapshots.\(UUID().uuidString)"
        guard let preferences = UserDefaults(suiteName: suite) else { return 1 }
        defer { preferences.removePersistentDomain(forName: suite) }
        let appState = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: preferences)

        appState.detectedDevices = [DeviceRegistry.classify(productName: "Demo Mouse", vendorID: 0,
                                                            productID: 0, transportRaw: "USB")]
        let windowSize = SettingsWindowLayout.initialSize
        var renderedFiles: [String] = []

        @discardableResult
        func render<V: View>(_ view: V, size: CGSize, scheme: ColorScheme, fileName: String,
                             floating: Bool = false) -> Bool {
            let root = view
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
            let wrapped = NSHostingController(rootView: root)
            wrapped.sizingOptions = []
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: floating ? [.borderless] : [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = fileName.hasPrefix("08-") ? "批量重命名" : appState.selectedSection.title
            window.toolbarStyle = .unified
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.isReleasedWhenClosed = false
            window.contentViewController = wrapped
            window.setContentSize(size)
            window.ignoresMouseEvents = true
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.center()
            let hosting = wrapped.view
            // Lists, tables and toolbars attach through the window on the next run-loop turn.
            defer { window.orderOut(nil); window.contentViewController = nil }
            window.orderBack(nil)
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.28))
            // A test runner may capture this window alone to include compositor-only effects.
            if ProcessInfo.processInfo.environment["MACMOUSE_SNAPSHOT_WINDOW_IDS"] == "1" {
                let marker = "MacMouseSnapshot \(window.windowNumber) \(fileName)\n"
                FileHandle.standardOutput.write(Data(marker.utf8))
                RunLoop.current.run(until: Date().addingTimeInterval(0.45))
            }
            window.displayIfNeeded()
            hosting.layoutSubtreeIfNeeded()

            guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
                return false
            }
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            guard let pngData = rep.representation(using: .png, properties: [:]) else {
                return false
            }
            let outURL = outputDir.appendingPathComponent(fileName)
            do {
                try pngData.write(to: outURL, options: .atomic)
                renderedFiles.append(outURL.path)
                return true
            } catch {
                fputs("Failed writing \(fileName): \(error)\n", stderr)
                return false
            }
        }

        appState.selectedSection = .keys
        render(MainSettingsView(appState: appState), size: CGSize(width: 964, height: 630),
               scheme: .light, fileName: "44-keys-small.png")
        appState.selectedButton = .back
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "01-keys-back-light.png")
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .dark, fileName: "02-keys-back-dark.png")

        appState.config.preferences.finish = .moon
        appState.selectedButton = .middle
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "03-keys-light-moon.png")
        appState.selectedButton = .right
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "13-keys-right.png")
        appState.selectedButton = .middle

        appState.selectedSection = .menu
        appState.selectedScene = .many
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "04-finder-menu-light.png")

        appState.selectedSection = .panel
        appState.selectedContext = .finder
        appState.selectedSlot = 7
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "05-radial-panel-light.png")

        appState.selectedSection = .scroll
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "06-scroll-light.png")

        appState.selectedSection = .general
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "07-general-light.png")

        _ = render(BatchRenameSheet(appState: appState, realURLs: nil), size: CGSize(width: 556, height: 470), scheme: .light, fileName: "08-batch-rename-sheet.png")

        appState.selectedSection = .library
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "09-actions-light.png")
        appState.selectedSection = .rules
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "10-rules-light.png")
        // Exercise the restored narrow frame that originally cropped both edges,
        // then the smallest split layout with the sidebar visible.
        let access = appState.mouseAccess
        appState.eventTapController.onAccessChanged?(.missing)
        let restored = CGSize(width: 823, height: 722)
        for (pane, file) in [(SettingsSection.general, "63-general-restored.png"),
                             (.keys, "64-keys-restored.png"), (.panel, "65-panel-restored.png")] {
            appState.selectedSection = pane
            render(MainSettingsView(appState: appState), size: restored, scheme: .light, fileName: file)
        }
        for (index, pane) in SettingsSection.navigationOrder.enumerated() {
            appState.selectedSection = pane
            let frame = CGSize(width: SettingsWindowLayout.collapseWidth, height: 620)
            render(MainSettingsView(appState: appState), size: frame, scheme: .light,
                   fileName: "\(66 + index)-compact-\(pane.rawValue).png")
        }
        appState.eventTapController.onAccessChanged?(access)
        appState.selectedSection = .panel
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .dark, fileName: "11-panel-dark.png")
        appState.selectedSection = .menu
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .dark, fileName: "12-finder-dark.png")

        // Keep development previews independent of local AI tools and accounts.
        appState.selectedSection = .aiServices
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "14-ai-services.png")
        appState.selectedSection = .skills
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "15-ai-skills.png")
        _ = render(AISkillEditor(ai: appState.ai, skill: AISkill.defaults[0]), size: CGSize(width: 550, height: 570), scheme: .light, fileName: "16-ai-editor.png")
        let session = AISession()
        session.skill = AISkill.defaults[0]
        session.serviceID = appState.ai.settings.defaultService
        session.input = "嗯，明天评审之前，我想先把界面发给大家看一下，顺便收一下反馈。"
        session.result = "我想在明天评审前把界面发给大家，提前收集反馈。"
        _ = render(AIPanelView(ai: appState.ai, session: session), size: CGSize(width: AIPanelLayout.width, height: AIPanelLayout.compactHeight), scheme: .dark, fileName: "17-ai-panel.png", floating: true)
        appState.selectedSection = .aiServices
        let item = appState.ai.points.first ?? AIPoint.supported[0]
        _ = render(AIServiceEditor(ai: appState.ai, item: item), size: CGSize(width: 510, height: 455), scheme: .light, fileName: "18-ai-service-editor.png")
        appState.ai.shutdown()
        appState.selectedSection = .panel
        appState.selectedContext = .finder
        appState.config.usesAppPanels = true
        appState.config.editPanel(.finder) {
            $0.hiddenSlots = [1, 3, 5, 7]
            $0.tools = ["ai", "clipboard", "commands"]
        }
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "19-panel-custom.png")
        appState.config.editPanel(.finder) { $0.showWheel = false }
        _ = render(MainSettingsView(appState: appState), size: windowSize, scheme: .dark, fileName: "20-panel-tools-only.png")

        // Disposable fixtures keep clipboard content, live Finder selections,
        // and the user's recent destinations out of development snapshots.
        let names = ["界面参考.png", "需求说明.pdf", "录屏.mp4", "更新说明.md", "预算.csv", "配色.jpg"]
        let source = tempConfigDir.appendingPathComponent("待整理", isDirectory: true)
        let files = names.map { source.appendingPathComponent($0) }
        let target = tempConfigDir.appendingPathComponent("项目资料", isDirectory: true)
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            for file in files { try Data().write(to: file) }
            try Data().write(to: target.appendingPathComponent(names[0]))
        } catch { return 1 }
        preferences.set(["/Mouseaim-Demo/Documents/项目资料"], forKey: "fileDestinations.favorites")
        let sampleFiles = files + [target.appendingPathComponent(names[0])]
        let basketBoard = NSPasteboard.withUniqueName()
        defer { basketBoard.releaseGlobally() }
        let basket = FileBasketController(previewURLs: sampleFiles, pasteboard: basketBoard, showWindows: false)
        basket.onPasteRequest = {}
        basket.finishCollection(basket.beginCollection(), web: .text("整理需求时，保留用户原话中的关键约束。"))
        let textDeadline = Date().addingTimeInterval(3)
        while basket.collecting && Date() < textDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        guard let excerpt = basket.contents.items.last, basket.textPreviews[excerpt] != nil else { return 1 }
        // Exercise the same async image and excerpt paths as a real collection.
        let demoBasket = FileBasketController(previewURLs: Array(files[1...4]) + [target],
                                              pasteboard: basketBoard, showWindows: false)
        demoBasket.onPasteRequest = {}
        for filename in ["03-keys-light-moon.png", "05-radial-panel-light.png"] {
            guard let data = try? Data(contentsOf: outputDir.appendingPathComponent(filename)) else { return 1 }
            demoBasket.addImage(data)
        }
        demoBasket.finishCollection(demoBasket.beginCollection(), web: .text("评审时请保留用户原话中的关键约束。"))
        let sampleDeadline = Date().addingTimeInterval(4)
        while demoBasket.collecting && Date() < sampleDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        guard demoBasket.thumbnails.count == 2 else { return 1 }
        render(FileBasketView(basket: demoBasket), size: demoBasket.panelSize,
               scheme: .light, fileName: "21-file-basket.png", floating: true)
        render(FileBasketView(basket: demoBasket).padding(28).background { WheelBackdrop() },
               size: CGSize(width: demoBasket.panelSize.width + 56, height: demoBasket.panelSize.height + 56),
               scheme: .light, fileName: "61-basket-on-desktop.png", floating: true)
        demoBasket.shutdown()
        basket.remove(excerpt)
        let empty = FileBasketController(pasteboard: basketBoard, showWindows: false)
        render(FileBasketView(basket: empty), size: empty.panelSize,
               scheme: .dark, fileName: "22-basket-empty.png", floating: true)
        for count in 1...2 {
            let small = FileBasketController(previewURLs: Array(files.prefix(count)),
                                             pasteboard: basketBoard, showWindows: false)
            small.onPasteRequest = {}
            render(FileBasketView(basket: small).padding(24).background { WheelBackdrop() },
                   size: CGSize(width: small.panelSize.width + 48, height: small.panelSize.height + 48),
                   scheme: .light, fileName: "\(78 + count)-basket-\(count).png", floating: true)
            small.shutdown()
        }
        let chooser = FileDestinationController(sources: Array(files.prefix(4)), mode: .move, defaults: preferences)
        let destinationSize = CGSize(width: 610, height: 460)
        render(FileDestinationView(model: chooser), size: destinationSize, scheme: .light,
               fileName: "23-destinations.png", floating: true)
        chooser.choose(target)
        let previewDeadline = Date().addingTimeInterval(3)
        while chooser.busy && Date() < previewDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        guard chooser.preview?.entries.first?.isRenamed == true else { return 1 }
        render(FileDestinationView(model: chooser), size: destinationSize, scheme: .dark,
               fileName: "24-transfer-preview.png", floating: true)
        render(ClipboardExportView(content: .text(#"{"project":"Mouseaim","version":"1.16"}"#),
                                   directory: URL(fileURLWithPath: "/Mouseaim-Demo/Documents"), format: .json,
                                   onCancel: {}, onSaved: { _ in }), size: CGSize(width: 488, height: 314),
               scheme: .light, fileName: "25-save-clipboard.png", floating: true)
        render(OfferContent(status: "已复制", record: {}, add: {}, pin: {}, close: {}, exited: {}),
               size: CGSize(width: 410, height: 68), scheme: .light, fileName: "26-screenshot-actions.png", floating: true)
        appState.selectedSection = .menu
        appState.selectedScene = .space
        render(MainSettingsView(appState: appState), size: windowSize,
               scheme: .light, fileName: "27-finder-space.png")

        appState.selectedSection = .capture
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "28-archive.png")
        let items: [PinOverviewController.Item] = renderedFiles.prefix(10).compactMap { path in
            guard let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { return nil }
            return .init(id: UUID(), image: image)
        }
        guard items.count == 10,
              let sample = NSImage(contentsOf: outputDir.appendingPathComponent("21-file-basket.png"))?
                .cgImage(forProposedRect: nil, context: nil, hints: nil) else { return 1 }
        var document = PinEditorDocument(image: sample)
        let scale = CGFloat(sample.width) / 436
        document.apply(.mask, from: CGPoint(x: 33 * scale, y: 115 * scale), to: CGPoint(x: 105 * scale, y: 130 * scale))
        document.apply(.arrow, from: CGPoint(x: 307 * scale, y: 163 * scale), to: CGPoint(x: 344 * scale, y: 133 * scale))
        for theme in [ColorScheme.light, .dark] {
            render(PinEditorPreview(image: document.image), size: CGSize(width: 676, height: 488),
                   scheme: theme, fileName: theme == .light ? "29-editor.png" : "30-editor-dark.png", floating: true)
        }
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        history.onPin = { _, _ in }
        history.onAddToBasket = { _ in }
        history.setEnabled(true)
        board.clearContents()
        board.setString("这几张图已经处理好了，请看一下。", forType: .string)
        history.recordChanges()
        history.recordRecording(URL(fileURLWithPath: "/Mouseaim-Demo/Documents/MouseAim/视频/录屏 12.46.mp4"), copied: false)
        guard let png = try? RegionCapture.encodePNG(document.image),
              history.copyScreenshot(id: UUID(), png: png) else { return 1 }
        render(ClipboardHistoryView(history: history).padding(24).background { WheelBackdrop() },
               size: CGSize(width: history.panelSize.width + 48, height: history.panelSize.height + 48),
               scheme: .dark, fileName: "31-history.png", floating: true)
        let overview = PinOverviewController(onEdit: { _ in }, onExport: { _ in nil }, onDismiss: {})
        overview.prepare(items: items, selection: [items[0].id, items[2].id, items[6].id])
        let layout = PinOverviewLayout(count: items.count, available: windowSize)
        render(PinOverviewView(overview: overview, layout: layout), size: layout.panelSize,
               scheme: .light, fileName: "32-overview.png", floating: true)
        render(PinOverviewView(overview: overview, layout: layout).padding(28).background { WheelBackdrop() },
               size: CGSize(width: layout.panelSize.width + 56, height: layout.panelSize.height + 56),
               scheme: .dark, fileName: "62-pins-on-desktop.png", floating: true)
        for count in 1...2 {
            overview.prepare(items: Array(items.prefix(count)), selection: [items[0].id])
            let small = PinOverviewLayout(count: count, available: windowSize)
            render(PinOverviewView(overview: overview, layout: small).padding(24).background { WheelBackdrop() },
                   size: CGSize(width: small.panelSize.width + 48, height: small.panelSize.height + 48),
                   scheme: .light, fileName: "\(80 + count)-pins-\(count).png", floating: true)
        }
        basket.setSelection([files[0].path, files[3].path, sampleFiles[6].path])
        for theme in [ColorScheme.light, .dark] {
            render(BasketCollectionBar(basket: basket), size: CGSize(width: 546, height: 66),
                   scheme: theme, fileName: theme == .light ? "33-collect.png" : "34-collect-dark.png", floating: true)
        }
        basket.copyPaths()
        render(FileBasketView(basket: basket), size: basket.panelSize, scheme: .dark,
               fileName: "35-basket-paths.png", floating: true)
        basket.copyNames()
        render(FileBasketView(basket: basket), size: basket.panelSize, scheme: .light,
               fileName: "36-basket-names.png", floating: true)
        basket.copyPaths()
        basket.toggleSelection(basket.contents.items[2])
        render(FileBasketView(basket: basket), size: basket.panelSize, scheme: .light,
               fileName: "37-basket-refresh.png", floating: true)
        var feedback = ""
        basket.onFeedback = { feedback = $0 }
        basket.collectImage(png, id: UUID())
        let basketDeadline = Date().addingTimeInterval(3)
        while basket.collecting && Date() < basketDeadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        guard let temporary = basket.contents.items.last, basket.isTemporary(temporary) else { return 1 }
        basket.setSelection([files[1].path, files[3].path, temporary.id])
        basket.copyPaths()
        render(FileBasketView(basket: basket), size: basket.panelSize, scheme: .dark,
               fileName: "38-basket-temporary.png", floating: true)
        render(QuickToolNotice.bubble(feedback, nearPointer: true).fixedSize(), size: CGSize(width: 348, height: 84),
               scheme: .dark, fileName: "39-basket-path-notice.png", floating: true)
        basket.clear()
        basket.collect([files[3]])
        render(QuickToolNotice.bubble(feedback, nearPointer: true).fixedSize(), size: CGSize(width: 328, height: 64),
               scheme: .light, fileName: "40-basket-collected.png", floating: true)
        basket.shutdown()
        for (section, file) in [(SettingsSection.basket, "41-basket-settings.png"), (.clipboard, "42-clipboard.png"),
                                (.recording, "43-recording.png")] {
            appState.selectedSection = section
            render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: file)
        }
        render(PinEditorBar(tool: .mask, canUndo: true, canRedo: false, isDraft: true, action: { _ in }, move: { _ in }),
               size: CGSize(width: 820, height: 74), scheme: .light, fileName: "45-draft-editor.png", floating: true)
        appState.archive.behavior = .review
        appState.selectedSection = .capture
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .dark, fileName: "46-review.png")
        appState.selectedSection = .keys
        appState.selectedButton = .back
        appState.config = .default
        appState.config.keys[.back]?.click = "copy"
        appState.persistConfig(toast: "已设置为复制", undoableBinding: true)
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "47-undo.png")
        appState.undoBindingChange()
        let demo = RadialPanelOverlayState()
        demo.layout = MacMouseConfiguration.default.forBrowserWindow([
            BrowserTool("Notion Web Clipper"), BrowserTool("Obsidian Web Clipper")
        ]).panelLayout(for: .browser)
        demo.highlightedSlot = 1
        render(FloatingRadialOverlayView(state: demo).padding(24).background { WheelBackdrop() },
               size: CGSize(width: 408, height: 476),
               scheme: .light, fileName: "48-browser-wheel.png", floating: true)
        render(AIPanelView(ai: appState.ai, session: session).padding(28).background { WheelBackdrop() },
               size: CGSize(width: AIPanelLayout.width + 56, height: AIPanelLayout.compactHeight + 56), scheme: .light, fileName: "51-ai-panel-light.png", floating: true)
        appState.config.browserTools = demo.layout.tools
        render(RadialPanelView(appState: appState, browserPreview: true), size: CGSize(width: 854, height: 654),
               scheme: .light, fileName: "52-browser-settings.png", floating: true)
        let controls = RecordingControls()
        controls.set(.running, now: ProcessInfo.processInfo.systemUptime - 24)
        render(RecordingBar(controls: controls), size: CGSize(width: 356, height: 72),
               scheme: .light, fileName: "49-recording-toolbar.png", floating: true)
        render(RecordingPreview(controls: controls), size: CGSize(width: 876, height: 586),
               scheme: .light, fileName: "53-recording-mask.png", floating: true)
        appState.selectedButton = .left
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .light, fileName: "50-keys-left.png")
        appState.config = .default
        appState.selectedSection = .panel
        render(MainSettingsView(appState: appState), size: CGSize(width: 964, height: 630),
               scheme: .light, fileName: "54-panel-small.png")
        appState.selectedSection = .keys
        appState.selectedButton = .middle
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .dark, fileName: "55-mouse-dark.png")
        let draft = AISession()
        draft.skill = AISkill.defaults.first
        draft.serviceID = session.serviceID
        draft.input = session.input
        render(AIPanelView(ai: appState.ai, session: draft).padding(28).background { WheelBackdrop() },
               size: CGSize(width: AIPanelLayout.width + 56, height: AIPanelLayout.compactHeight + 56),
               scheme: .light, fileName: "56-ai-input.png", floating: true)
        let exampleSource = "Review the latest changes before sharing."
        let exampleSize = TranslationLayout(text: exampleSource).size
        render(SelectionTranslationView(text: exampleSource,
                                        preview: "分享前请检查最新改动。").padding(24).background { WheelBackdrop() },
               size: CGSize(width: exampleSize.width + 48, height: exampleSize.height + 48), scheme: .light, fileName: "57-translation.png", floating: true)
        render(OfferContent(status: "录屏已保存并复制", record: nil, add: {}, open: {}, gif: {}, close: {}, exited: {}),
               size: CGSize(width: 480, height: 72), scheme: .light, fileName: "60-recording-saved.png", floating: true)
        controls.set(.paused)
        render(RecordingBar(controls: controls), size: CGSize(width: 356, height: 72),
               scheme: .dark, fileName: "58-recording-paused.png", floating: true)
        render(FloatingRadialOverlayView(state: demo).padding(24).background { WheelBackdrop() },
               size: CGSize(width: 408, height: 476), scheme: .dark, fileName: "59-browser-dark.png", floating: true)
        let article = AISession()
        article.skill = session.skill
        article.serviceID = session.serviceID
        article.input = String(repeating: "核对当前窗口的内容布局。缩小时保持字号，在展开边栏后仍能找到常用操作。\n", count: 12)
        let articleSize = AIPanelLayout.size(input: article.input, result: "")
        render(AIPanelView(ai: appState.ai, session: article).padding(24).background { WheelBackdrop() },
               size: CGSize(width: articleSize.width + 48, height: articleSize.height + 48),
               scheme: .dark, fileName: "83-ai-long.png", floating: true)
        appState.selectedSection = .keys
        render(MainSettingsView(appState: appState), size: SettingsWindowLayout.minimumSize,
               scheme: .light, fileName: "84-minimum.png")
        // What if the user chooses to reveal the sidebar at minimum width?
        let narrow = CGSize(width: SettingsWindowLayout.minimumSize.width
                            - SettingsWindowLayout.sidebarRange.upperBound - 1, height: 495)
        appState.eventTapController.onAccessChanged?(.missing)
        render(GeneralSettingsView(appState: appState), size: narrow, scheme: .light,
               fileName: "85-narrow-general.png", floating: true)
        render(RadialPanelView(appState: appState), size: narrow, scheme: .light,
               fileName: "86-narrow-panel.png", floating: true)
        appState.config.usesAppPanels = true
        render(AppRulesView(appState: appState), size: narrow, scheme: .light,
               fileName: "87-narrow-rules.png", floating: true)
        render(KeysGesturesView(appState: appState), size: narrow, scheme: .dark,
               fileName: "88-narrow-keys.png", floating: true)
        appState.config.keys[.middle] = KeyBinding(click: "clipboard", hold: "mission", drag: "spaces",
                                                  left: "kbd-⌘⇧T", right: "forward")
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .light,
               fileName: "89-middle-custom.png")
        let dragTarget = MouseBindingTarget.middleLeft
        render(ActionPickerSheet(title: dragTarget.title, actionIDs: dragTarget.choices(in: appState.config),
                                 currentActionID: dragTarget.actionID(in: appState.config),
                                 customActions: appState.config.customActions, allowShortcutRecording: true) { _ in },
               size: CGSize(width: 424, height: 510), scheme: .light, fileName: "90-middle-picker.png", floating: true)
        // Exercise the laptop-only layout even on a build Mac with a mouse.
        appState.detectedDevices = []
        appState.eventTapController.onAccessChanged?(.global)
        appState.selectedButton = .right
        appState.selectedSection = .keys
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .light,
               fileName: "91-trackpad-right.png")
        appState.selectedSection = .general
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .light,
               fileName: "92-trackpad-general.png")
        appState.config.preferences.deviceScope = .allExternalMice
        appState.detectedDevices = [
            DeviceRegistry.classify(productName: DeviceRegistry.hardwareModel, vendorID: DeviceRegistry.asusVendorID,
                                    productID: DeviceRegistry.harpeAceBluetoothPID, transportRaw: "Bluetooth"),
            DeviceRegistry.classify(productName: "MX Master 3S", vendorID: 0, productID: 0, transportRaw: "Bluetooth")
        ]
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .light,
               fileName: "93-mixed-general.png")
        appState.selectedSection = .keys
        render(MainSettingsView(appState: appState), size: windowSize, scheme: .light,
               fileName: "94-mixed-right.png")
        let help = SettingsHelp(section: .keys, button: .right, config: appState.config)
        render(help, size: CGSize(width: 326, height: 340), scheme: .light,
               fileName: "95-right-help.png", floating: true)
        render(SettingsHelp(section: .general, button: .right, config: appState.config),
               size: CGSize(width: 326, height: 340), scheme: .dark,
               fileName: "96-general-help-dark.png", floating: true)
        appState.shutdown()
        print("Rendered \(renderedFiles.count) offscreen UI snapshots")
        return renderedFiles.count == 96 ? 0 : 1
    }
}

@MainActor
final class MacMouseAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let allowEventTap: Bool
    private let startInBackground: Bool
    private var appState: AppState?
    private var mainWindow: NSWindow?
    private var statusBarController: StatusBarController?
    /// Buffers URLs delivered on cold launch before `applicationDidFinishLaunching` finishes initializing `appState`.
    private var pendingOpenURLs: [URL] = []

    init(allowEventTap: Bool, startInBackground: Bool) {
        self.allowEventTap = allowEventTap
        self.startInBackground = startInBackground
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Read the event before initializing services that could run a nested event loop.
        let menuBarOnly = startInBackground || Self.isBackgroundLaunch(NSAppleEventManager.shared().currentAppleEvent)
        let state = AppState(allowEventTap: allowEventTap, startMonitors: true)
        self.appState = state
        NSApp.servicesProvider = state.servicesProvider
        installMainMenu()

        state.onRequireMainWindowForSheet = { [weak self] in
            self?.showMainWindow(activate: true)
        }

        statusBarController = StatusBarController(
            appState: state,
            onShowSettings: { [weak self] in self?.showMainWindow(activate: true) },
            onOpenRealFileTools: { [weak self] in
                self?.appState?.selectedSection = .menu
                self?.appState?.useRealFilesMode = true
                self?.showMainWindow(activate: true)
            },
            onQuit: { NSApp.terminate(nil) }
        )
        statusBarController?.install()
        state.onStatusChanged = { [weak self] in
            self?.statusBarController?.rebuildMenu()
        }

        if !menuBarOnly {
            showMainWindow(activate: false)
        }

        // Drain any URLs received during cold start!
        if !pendingOpenURLs.isEmpty {
            let queued = pendingOpenURLs
            pendingOpenURLs.removeAll()
            for url in queued {
                state.servicesProvider.handleIncomingURL(url)
            }
        }
    }

    // This flag describes this particular launch, independent of the login-item switch.
    nonisolated static func isBackgroundLaunch(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventClass == kCoreEventClass,
              event.eventID == kAEOpenApplication || event.eventID == kAEReopenApplication,
              let reason = event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
        else { return false }
        return reason == keyAELaunchedAsLogInItem || reason == keyAELaunchedAsServiceItem
    }

    private func installMainMenu() {
        let main = NSMenu()
        func group(_ title: String) -> NSMenu {
            let holder = main.addItem(withTitle: title, action: nil, keyEquivalent: "")
            let menu = NSMenu(title: title)
            holder.submenu = menu
            return menu
        }
        let app = group("Mouseaim")
        app.addItem(withTitle: "关于 Mouseaim", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "隐藏 Mouseaim", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "退出 Mouseaim", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let edit = group("编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let view = group("显示")
        for pane in SettingsSection.navigationOrder {
            let item = view.addItem(withTitle: pane.title, action: #selector(selectPane(_:)), keyEquivalent: pane.keyEquivalent)
            item.target = self
            item.representedObject = pane.rawValue
        }
        let window = group("窗口")
        window.addItem(withTitle: "关闭", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = window
        NSApp.mainMenu = main
    }

    @objc private func showSettings() { showMainWindow(activate: true) }

    @objc private func selectPane(_ sender: NSMenuItem) {
        guard mainWindow?.attachedSheet == nil, let raw = sender.representedObject as? String,
              let section = SettingsSection(rawValue: raw) else { return }
        appState?.selectSection(section)
        showMainWindow(activate: true)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        appState?.refreshPermissionsAndDevices()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !Self.isBackgroundLaunch(NSAppleEventManager.shared().currentAppleEvent) else { return false }
        if mainWindow?.isVisible != true || mainWindow?.isMiniaturized == true {
            showMainWindow(activate: true)
            return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === mainWindow else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let state = appState, state.destinations.busy || state.clipboardExport.isSaving || state.fileBasket.isBusy {
            let alert = NSAlert()
            alert.messageText = "正在处理文件"
            alert.informativeText = "请等文件操作完成后再退出 Mouseaim。"
            alert.addButton(withTitle: "好")
            alert.runModal()
            return .terminateCancel
        }
        guard let state = appState, state.recorder.isRecording else { return .terminateNow }
        state.afterRecording = {
            Task { @MainActor in NSApp.reply(toApplicationShouldTerminate: true) }
        }
        state.recorder.stop()
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.shutdown()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let state = appState else {
            pendingOpenURLs.append(contentsOf: urls)
            return
        }
        for url in urls {
            state.servicesProvider.handleIncomingURL(url)
        }
    }

    private func showMainWindow(activate: Bool) {
        guard let state = appState else { return }
        if NSApp.activationPolicy() == .accessory {
            NSApp.setActivationPolicy(.regular)
        }

        if let window = mainWindow {
            if activate {
                window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } else {
                window.orderFront(nil)
            }
            return
        }

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: SettingsWindowLayout.initialSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Mouseaim"
        window.isRestorable = false
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.delegate = self
        let root = NSHostingController(rootView: MainSettingsView(appState: state))
        root.sizingOptions = []
        window.contentViewController = root
        window.setContentSize(SettingsWindowLayout.initialSize)
        if !window.setFrameUsingName("MacMouseSettingsWindow") { window.center() }
        window.setFrameAutosaveName("MacMouseSettingsWindow")
        SettingsWindowLayout.constrain(window)
        if activate {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderFront(nil)
        }
        self.mainWindow = window
    }
}

/// Reuse the actual mask and controls over the built-in sample wallpaper.
private struct RecordingPreview: View {
    let controls: RecordingControls
    struct Mask: NSViewRepresentable {
        var size: CGSize
        var area: CGRect
        func makeNSView(context: Context) -> RecordingMask { RecordingMask(size: size, area: area) }
        func updateNSView(_ nsView: RecordingMask, context: Context) {}
    }

    var body: some View {
        let size = CGSize(width: 876, height: 586)
        let area = CGRect(x: 156, y: 82, width: 564, height: 392)
        let bar = RecordingOverlay.position(area: area, size: RecordingBar.size,
                                            visible: CGRect(origin: .zero, size: size))
        ZStack {
            WheelBackdrop().scaleEffect(1.1)
            Mask(size: size, area: area)
            RecordingBar(controls: controls).position(x: bar.midX, y: size.height - bar.midY)
        }.frame(width: size.width, height: size.height)
    }
}
