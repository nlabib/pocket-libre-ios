import SwiftUI

struct ActionChecklist: View {
    let actions: [ActionEntry]
    let completed: Set<String>
    let toggle: (ActionEntry, Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Action items", systemImage: "checklist")
                .font(.headline)
            ForEach(actions) { action in
                let done = completed.contains(action.task)
                Button {
                    toggle(action, !done)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(done ? Color.green : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.task)
                                .strikethrough(done)
                                .foregroundStyle(done ? .secondary : .primary)
                            let meta = [action.owner, action.deadline ?? ""].filter { !$0.isEmpty }
                            if !meta.isEmpty {
                                Text(meta.joined(separator: " · "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.selection, trigger: done)
            }
        }
        .card()
    }
}
