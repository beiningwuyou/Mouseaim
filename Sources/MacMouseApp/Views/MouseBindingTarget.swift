import MacMouseCore

/// The editable gestures shared by the button settings and action library.
enum MouseBindingTarget: String, Identifiable, CaseIterable, Hashable {
    case middleClick, middleHold, middleUp, middleLeft, middleRight, frontClick, backClick

    var id: String { rawValue }

    var button: MouseButtonID {
        switch self {
        case .frontClick: .front
        case .backClick: .back
        default: .middle
        }
    }

    var title: String { "\(button.title) · \(gestureTitle)" }

    var gestureTitle: String {
        switch self {
        case .middleClick, .frontClick, .backClick: "单击"
        case .middleHold: "长按"
        case .middleUp: "长按后上滑"
        case .middleLeft: "向左拖动"
        case .middleRight: "向右拖动"
        }
    }

    var symbol: String {
        switch self {
        case .middleClick, .frontClick, .backClick: "cursorarrow.click"
        case .middleHold: "timer"
        case .middleUp: "arrow.up"
        case .middleLeft: "arrow.left"
        case .middleRight: "arrow.right"
        }
    }

    private var field: WritableKeyPath<KeyBinding, String> {
        switch self {
        case .middleClick, .frontClick, .backClick: \.click
        case .middleHold: \.hold
        case .middleUp: \.holdUp
        case .middleLeft: \.left
        case .middleRight: \.right
        }
    }

    func actionID(in config: MacMouseConfiguration) -> String {
        config.binding(for: button)[keyPath: field]
    }

    func unassignedTitle(in config: MacMouseConfiguration) -> String? {
        self == .middleUp && config.binding(for: .middle).hold == "panel" ? "沿用圆盘顶部" : nil
    }

    func actionTitle(in config: MacMouseConfiguration) -> String {
        let id = actionID(in: config)
        if id == "none", let label = unassignedTitle(in: config) { return label }
        return ActionCatalog.descriptor(for: id, customActions: config.customActions).title
    }

    func choices(in config: MacMouseConfiguration) -> [String] {
        var ids = [actionID(in: config), actionID(in: .default)]
        if field == \.click { ids.append("native") }
        ids.append("none")
        ids += ActionCatalog.assignableActionIDs(
            customActions: config.customActions, excluding: self == .middleHold ? [] : ["panel"]
        )
        var seen = Set<String>()
        return ids.filter {
            !$0.hasPrefix("kbd-") && config.customActions[$0]?.type != .shortcut && seen.insert($0).inserted
        }
    }

    @MainActor
    func assign(_ action: String, to appState: AppState) {
        guard action != actionID(in: appState.config), choices(in: appState.config).contains(action) else { return }
        var binding = appState.config.binding(for: button)
        binding[keyPath: field] = action
        appState.config.keys[button] = binding
        appState.persistConfig(toast: "已更新\(button.title)\(gestureTitle)", undoableBinding: true)
    }
}
