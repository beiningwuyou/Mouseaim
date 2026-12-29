import AppKit
import MacMouseCore
import SwiftUI

extension ActionDescriptor {
    func matchesActionSearch(_ term: String) -> Bool {
        title.localizedCaseInsensitiveContains(term) || shortTitle.localizedCaseInsensitiveContains(term)
            || id.localizedCaseInsensitiveContains(term)
            || (id == "phrases" && SettingsSection.phrases.title.localizedCaseInsensitiveContains(term))
    }
}

/// The same native search field is used in sheets and in the window detail pane.
struct ActionSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String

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
        context.coordinator.value = $text
        if view.stringValue != text { view.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(value: $text) }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var value: Binding<String>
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
    var unassignedTitle: String? = nil
    let onSelect: (String) -> Void

    @State private var query = ""

    private func descriptor(_ id: String) -> ActionDescriptor {
        if id == "none", let unassignedTitle {
            return ActionDescriptor(id: id, title: unassignedTitle, symbolName: "arrow.uturn.backward")
        }
        return ActionCatalog.descriptor(for: id, customActions: customActions)
    }

    private var filteredIDs: [String] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return actionIDs }
        return actionIDs.filter { id in
            descriptor(id).matchesActionSearch(term)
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
                let item = descriptor(id)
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
                Spacer()
                Button("取消") { dismiss() }
            }
        }
        .padding(22)
        .frame(width: 424)
    }
}
