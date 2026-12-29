import AppKit
import Combine
import Foundation
import MacMouseCore

@MainActor
public final class AppState: ObservableObject {
    @Published public var config: MacMouseConfiguration
    var savedConfig: MacMouseConfiguration
    let navigationDefaults: UserDefaults?
    @Published public var selectedSection: SettingsSection { didSet { saveLocation() } }
    @Published public var selectedButton: MouseButtonID { didSet { saveLocation() } }
    @Published public var selectedScene: FinderScene { didSet { saveLocation() } }
    @Published public var selectedContext: PanelContext { didSet { saveLocation() } }
    @Published public var selectedSlot: Int { didSet { saveLocation() } }
    @Published var mousePaused = false
    @Published var lastExternalApp: NSRunningApplication?
    @Published var showingGuide = false
    var guidePending = false
    @Published var saveFailed = false
    @Published var confirmingPause = false
    @Published var previousBindings: [MouseButtonID: KeyBinding]?

    // Sample preview files (non-destructive demo mode matching MacMouse-Design.html)
    @Published public var sampleFiles: [String] = MacMouseConfiguration.defaultSampleFiles
    @Published public var undoSampleFiles: [String]? = nil

    // Real filesystem workspace (for direct real file/folder operations & FinderSync/NSServices handoffs)
    @Published public var useRealFilesMode: Bool = false
    @Published public var realTargetDirectory: URL? = nil
    @Published public var realSelectedURLs: [URL] = []
    @Published public var lastRealRenameTransaction: RenameTransaction? = nil

    let runtimeTasks = RuntimeTasks()
    @Published public var detectedDevices: [DetectedMouseDevice] = []
    @Published public internal(set) var mouseAccess: MouseAccess = .missing
    @Published public internal(set) var requestedAccess = false
    @Published public var eventTapStatus: EventTapStatus = .inactive(reason: "未启动")
    @Published public var finderSyncBundlePresent: Bool = false
    @Published public var isFinderSyncEnabled: Bool = false
    @Published var finderSyncStatus: FinderSyncRuntimeStatus = .offline
    @Published var reconnectingFinderSync = false
    @Published var screenCaptureAllowed = false
    @Published var requestedScreenCapture = false
    private(set) var monitorRuntime = false
    @Published var loginItem = LoginItemState(status: .notRegistered)
    @Published var updatingLoginItem = false

    // UI transient state & confirmation sheets
    @Published public var toastMessage: String? = nil
    @Published var finderSheet: FinderSheet?
    @Published public var presentedLiveRadialContext: PanelContext? = nil

    public let configStore: ConfigStore
    public let hidMonitor: HIDDeviceMonitor
    public let eventTapController: EventTapController
    public let servicesProvider: MacMouseServicesProvider
    let clipboardHistory = ClipboardHistory()
    let phrases: PhraseLibrary
    let archive: CaptureArchive
    let screenshotPins: ScreenshotPins
    let fileBasket = FileBasketController()
    let basketReads = BasketReads()
    let destinations: FileDestinationController
    let clipboardExport = ClipboardExportController()
    let ai: AIWorkspace
    let quickSkillMenu = QuickSkillMenu()
    let shortcutLibrary = ShortcutLibrary()
    let recorder = RegionRecorder()
    let notice = QuickToolNotice()
    @Published private(set) var isRecording = false
    var afterRecording: (() -> Void)?

    var toastDismissTask: Task<Void, Never>?
    public var onStatusChanged: (() -> Void)?
    public var onRequireMainWindowForSheet: (() -> Void)?

    public init(
        configStore: ConfigStore = ConfigStore(),
        allowEventTap: Bool = true,
        startMonitors: Bool = true,
        preferences: UserDefaults? = nil
    ) {
        self.configStore = configStore
        let defaults = preferences ?? .standard
        let archive = CaptureArchive(support: configStore.baseDirectory, defaults: defaults)
        self.destinations = FileDestinationController(defaults: defaults)
        self.archive = archive
        self.screenshotPins = ScreenshotPins(archive: archive, history: clipboardHistory)
        let localDefaults = startMonitors ? defaults : preferences
        self.phrases = PhraseLibrary(directory: configStore.baseDirectory)
        self.ai = AIWorkspace(directory: configStore.baseDirectory, live: startMonitors, preferences: localDefaults)
        let loaded = configStore.load()
        guidePending = allowEventTap && startMonitors && GuideLaunch.isNew(store: configStore, defaults: defaults)
        self.config = loaded
        self.savedConfig = loaded
        let location = SettingsLocation.load(from: localDefaults, fallback: loaded.preferences.lastSection)
        self.selectedSection = location.section
        self.selectedButton = location.button
        self.selectedScene = location.scene
        self.selectedContext = location.context
        self.selectedSlot = location.slot
        self.navigationDefaults = localDefaults
        self.hidMonitor = HIDDeviceMonitor()
        self.eventTapController = EventTapController(allowTapStart: allowEventTap)
        self.servicesProvider = MacMouseServicesProvider(configStore: configStore)

        clipboardHistory.privacy = ai.privacy
        wireRuntime()
        wireBasket()
        wireTransfers()
        wireFinderActions()
        wireCaptures()
        wireQuickTools()
        monitorRuntime = startMonitors && allowEventTap

        eventTapController.updateConfiguration(loaded)
        if startMonitors {
            syncQuickTools()
            servicesProvider.publishMenuSnapshot(from: loaded)
            startRuntimeMonitoring()
        } else {
            hidMonitor.scanNow()
        }
    }

    func syncRecordingFlag() { isRecording = recorder.isRecording }

    public func shutdown() {
        monitorRuntime = false
        toastDismissTask?.cancel()
        runtimeTasks.cancel()
        ai.shutdown()
        phrases.dismiss()
        clipboardHistory.shutdown()
        screenshotPins.shutdown()
        archive.flush()
        basketReads.shutdown(in: fileBasket)
        recorder.stop()
        eventTapController.stop(reason: "应用已退出")
        hidMonitor.stop()
    }
}
