import SwiftUI

struct ChatView: View {
    let chat: RecordingChat
    @State private var draft = ""
    @FocusState private var focused: Bool

    private static let ideas = ["What did we decide?", "What do I need to do next?", "What was left unresolved?",
                                "How did everyone feel about it?"]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if chat.messages.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Ask anything about this recording").font(.headline)
                                ForEach(Self.ideas, id: \.self) { idea in
                                    Button {
                                        Task { await chat.ask(idea) }
                                    } label: {
                                        Text(idea).padding(.horizontal, 6).padding(.vertical, 2)
                                    }
                                    .buttonStyle(.glass)
                                }
                            }
                            .padding(.top, 24)
                        }
                        ForEach(chat.messages) { message in
                            HStack {
                                if message.role == .user { Spacer(minLength: 40) }
                                MarkdownText(message.text)
                                    .padding(12)
                                    .background(message.role == .user ? Color.accentColor.opacity(0.18) : Color(.secondarySystemGroupedBackground),
                                                in: RoundedRectangle(cornerRadius: 18))
                                    .textSelection(.enabled)
                                if message.role == .assistant { Spacer(minLength: 40) }
                            }
                            .id(message.id)
                        }
                        if chat.thinking {
                            ProgressView().padding(.horizontal)
                        }
                        if let error = chat.error {
                            Text(error).font(.footnote).foregroundStyle(.orange).padding(.horizontal)
                        }
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: chat.messages.count) { _, _ in
                    if let last = chat.messages.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Ask about this recording", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focused)
                    .onSubmit(send)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22))
                Button("Send", systemImage: "arrow.up", action: send)
                    .labelStyle(.iconOnly)
                    .font(.headline)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || chat.thinking)
            }
            .padding()
        }
    }

    private func send() {
        let question = draft
        draft = ""
        Task { await chat.ask(question) }
    }
}
