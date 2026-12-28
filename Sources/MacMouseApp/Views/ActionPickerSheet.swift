import AppKit
import MacMouseCore
import SwiftUI

/// The same native search field is used in sheets and in the window detail pane.
struct ActionSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    var submit: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.update(_:))
        field.placeholderString = prompt
        field.setAccessibilityLabel(prompt)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ view: NSSearchField, context: Context) {
        context.coordinator.submit = submit
        context.coordinator.value = $text
        if view.stringValue != text { view.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(value: $text) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var value: Binding<String>
        var submit: (() -> Void)?

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard commandSelector == #selector(NSResponder.insertNewline(_:)), !textView.hasMarkedText(),
                  let submit else { return false }
            submit()
            return true
        }
        init(value: Binding<String>) { self.value = value }

        @objc func update(_ sender: NSSearchField) {
            if value.wrappedValue != sender.stringValue { value.wrappedValue = sender.stringValue }
        }

        func controlTextDidChange(_ notification: Notification) {
            if let sender = notification.object as? NSSearchField { update(sender) }
        }
    }
}

struct ActionPickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let actionIDs: [String]
    let currentActionID: String
    let customActions: [String: CustomAction]
    let allowShortcutRecording: Bool
    let onSelect: (String) -> Void

    @State private var query = ""
    @State private var showingRecorder = false

    private var filteredIDs: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return actionIDs }
        return actionIDs.filter { id in
            ActionCatalog.descriptor(for: id, customActions: customActions).title.localizedCaseInsensitiveContains(term)
                || id.localizedCaseInsensitiveContains(term)
                || customActions[id]?.target.localizedCaseInsensitiveContains(term) == true
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.bold())
            if actionIDs.count > 7 {
                ActionSearchField(text: $query, prompt: "搜索动作")
                    .frame(height: 24)
            }
            List(filteredIDs, id: \.self) { id in
                let item = ActionCatalog.descriptor(for: id, customActions: customActions)
                Button {
                    onSelect(id)
                    dismiss()
                } label: {
                    HStack {
                        Label(item.title, systemImage: item.symbolName).lineLimit(1)
                        Spacer()
                        if id == currentActionID {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(id == currentActionID ? .isSelected : [])
            }
            .listStyle(.inset)
            .alternatingRowBackgrounds()
            .clipShape(.rect(cornerRadius: 10))
            .frame(height: min(338, CGFloat(actionIDs.count) * 35 + 20))
            .overlay {
                if filteredIDs.isEmpty { ContentUnavailableView.search(text: query) }
            }
            HStack {
                if allowShortcutRecording {
                    Button("录制快捷键…", systemImage: "keyboard") { showingRecorder = true }
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 424)
        .sheet(isPresented: $showingRecorder) {
            ShortcutRecorderSheet { combo in
                onSelect("kbd-\(combo)")
                dismiss()
            }
        }
    }
}

struct ShortcutRecorderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onRecorded: (String) -> Void

    @State private var recordedCombo = ""
    @State private var isRecording = true
    @State private var monitor: Any?

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "keyboard")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("录制快捷键").font(.title3.bold())
            Text(isRecording ? "按下组合键，例如 ⇧⌘S。按 Esc 取消。" : "可点按下方的组合键重新录制。")
                .foregroundStyle(.secondary)
            Button {
                recordedCombo = ""
                isRecording = true
            } label: {
                Text(isRecording ? "等待按键…" : recordedCombo)
                    .font(.title3.monospaced())
                    .frame(minWidth: 180)
            }
            .controlSize(.large)
            .accessibilityHint("点按重新录制")
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("使用快捷键") {
                    onRecorded(recordedCombo)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(recordedCombo.isEmpty)
            }
            .padding(.top, 10)
        }
        .padding(22)
        .frame(width: 385)
        .onAppear { startMonitor() }
        .onDisappear { stopMonitor() }
    }

    private func startMonitor() {
        stopMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 0x35 { // Esc
                dismiss()
                return nil
            }
            guard isRecording else { return event }
            var mods: ShortcutModifiers = []
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.control) { mods.insert(.control) }
            if flags.contains(.option) { mods.insert(.option) }
            if flags.contains(.shift) { mods.insert(.shift) }
            if flags.contains(.command) { mods.insert(.command) }

            if let formatted = ShortcutParser.format(keyCode: event.keyCode, modifiers: mods) {
                recordedCombo = formatted
                isRecording = false
                return nil
            }
            return event
        }
    }

    private func stopMonitor() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }
}
