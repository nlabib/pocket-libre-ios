import SwiftUI

/// Renders the summaries' Markdown: headings, bullets and inline styling.
struct MarkdownText: View {
    let source: String
    init(_ source: String) { self.source = source }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(source.components(separatedBy: "\n").enumerated()), id: \.offset) { _, rawLine in
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("### ") {
                    inline(String(line.dropFirst(4))).font(.subheadline.bold()).padding(.top, 4)
                } else if line.hasPrefix("## ") {
                    inline(String(line.dropFirst(3))).font(.headline).padding(.top, 8)
                } else if line.hasPrefix("# ") {
                    inline(String(line.dropFirst(2))).font(.title3.bold()).padding(.top, 8)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                        inline(String(line.dropFirst(2)))
                    }
                } else if !line.isEmpty {
                    inline(line)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inline(_ text: String) -> Text {
        if let attributed = try? AttributedString(markdown: text,
                                                  options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
            return Text(attributed)
        }
        return Text(text)
    }
}
