import SwiftUI

/// Colors for branches, recordings and people, picked by a stable hash of the name.
enum Palette {
    static let colors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .indigo, .mint]

    static func color(for name: String) -> Color { colors[index(for: name)] }
    static func color(at index: Int) -> Color { colors[index % colors.count] }

    private static func index(for name: String) -> Int {
        name.unicodeScalars.reduce(0) { $0 + Int($1.value) } % colors.count
    }

    /// Colors for the people in one recording: everyone keeps their own
    /// unless someone before them already has it.
    static func colors(for names: [String]) -> [String: Color] {
        var used: Set<Int> = []
        var out: [String: Color] = [:]
        for name in names where out[name] == nil {
            if used.count == colors.count { used = [] }
            var index = index(for: name)
            while used.contains(index) { index = (index + 1) % colors.count }
            used.insert(index)
            out[name] = colors[index]
        }
        return out
    }
}

/// A person's photo, or their initials.
struct Avatar: View {
    @Environment(AppModel.self) private var model
    let name: String
    var color: Color?
    var size: CGFloat = 32

    var body: some View {
        let color = color ?? Palette.color(for: name)
        ZStack {
            if let image = photo {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                color.opacity(0.2)
                if name == "Speaker" {
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.45))
                        .foregroundStyle(color)
                } else {
                    Text(SpeakerName.initials(name))
                        .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(color)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    private var photo: UIImage? {
        _ = model.voices.photoVersion                   // draw again when a photo changes
        return model.voices.person(named: name).flatMap { model.voices.photo(of: $0.id) }.flatMap(UIImage.init(data:))
    }
}

/// Overlapping avatars, most talkative first.
struct AvatarStack: View {
    let names: [String]
    var size: CGFloat = 22

    var body: some View {
        HStack(spacing: -size * 0.28) {
            ForEach(names.prefix(4), id: \.self) { name in
                Avatar(name: name, size: size)
                    .background(Circle().fill(Color(.systemBackground)))
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.5))
            }
        }
        .accessibilityElement()
        .accessibilityLabel(names.joined(separator: ", "))
    }
}

extension View {
    func card() -> some View {
        padding()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
    }
}

extension Double {
    /// "4 min", "1 hr 20 min", "35 sec".
    var spokenLength: String {
        let whole = Duration.seconds(Int(rounded()))
        return self < 60 ? whole.formatted(.units(allowed: [.seconds], width: .abbreviated))
            : whole.formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}
