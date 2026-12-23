import SwiftUI

/// An edit that has been worked out but not written yet.
struct PendingSave: Identifiable {
    let id = UUID()
    let original: SSHConfig
    let edited: SSHConfig

    /// The lines that differ, in file order: a changed line shows as removed, then added.
    /// The tests use it to prove that only edited lines change.
    var changes: [LineChange] {
        let old = original.lines.map(\.text)
        let new = edited.lines.map(\.text)
        return new.difference(from: old).map { change in
            switch change {
            case .remove(let offset, let text, _):
                LineChange(kind: .removed, text: text, order: offset * 2)
            case .insert(let offset, let text, _):
                LineChange(kind: .added, text: text, order: offset * 2 + 1)
            }
        }
        .sorted { $0.order < $1.order }
    }
}

struct LineChange: Hashable, Identifiable {
    enum Kind { case removed, added }
    let kind: Kind
    let text: String
    /// Sort key that puts each removal just before what replaces it.
    let order: Int

    var id: Int { order }
}

/// The one layout every sheet in the app uses: a title, a grouped form, then Cancel and one
/// confirm button, so all of them look and behave the same.
struct FormSheet<Content: View>: View {
    let title: String
    let confirmLabel: String
    let canConfirm: Bool
    let confirm: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.headline)
                .padding([.horizontal, .top], 20)
            Form { content }
                .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(confirmLabel) {
                    dismiss()
                    confirm()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canConfirm)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
