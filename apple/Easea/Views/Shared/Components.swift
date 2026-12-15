import SwiftUI
import EaseaCore

/// Calm glass: near-black ground, soft glowing cards, thin numerals, small coloured status labels.
enum Theme {
    static let ground = Color(red: 0.043, green: 0.047, blue: 0.055)       // #0B0C0E
    static let card = Color(red: 0.082, green: 0.094, blue: 0.11)          // #15181C
    static let field = Color(red: 0.102, green: 0.114, blue: 0.129)        // #1A1D21
    static let pill = Color(red: 0.227, green: 0.243, blue: 0.27)          // #3A3E45
    static let brand = Color(red: 0.95, green: 0.953, blue: 0.96)          // #F2F3F5
    static let ink = brand
    static let secondary = Color(red: 0.62, green: 0.64, blue: 0.67)       // #9EA3AB
    static let tertiary = Color(red: 0.79, green: 0.80, blue: 0.83)        // #C9CDD3
    static let surface = card
    static let hairline = Color.white.opacity(0.06)
    // Status colours (each also differs in lightness).
    static let blue = Color(red: 0.43, green: 0.76, blue: 0.95)            // ready, not cut
    static let green = Color(red: 0.44, green: 0.83, blue: 0.64)           // edited
    static let amber = Color(red: 0.89, green: 0.80, blue: 0.48)           // time saved
    static let violet = Color(red: 0.55, green: 0.43, blue: 0.78)
    static let tones: [Color] = [Color(red: 0.17, green: 0.18, blue: 0.21), Color(red: 0.14, green: 0.19, blue: 0.22),
                                 Color(red: 0.19, green: 0.16, blue: 0.16)]

    static var background: some View { ground.ignoresSafeArea() }
}

/// A card with a soft coloured glow in one corner, as in the calm-glass look.
struct GlassCard<Content: View>: View {
    var glow: Color = Theme.blue
    var radius: CGFloat = 24
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    Theme.card
                    RadialGradient(colors: [glow.opacity(0.30), .clear], center: .topTrailing, startRadius: 0, endRadius: 260)
                    RadialGradient(colors: [glow.opacity(0.12), .clear], center: .bottomLeading, startRadius: 0, endRadius: 220)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// Title with a small coloured status underneath ("Newest video / READY TO CUT").
struct StatusTitle: View {
    let title: String
    let status: String
    var color: Color = Theme.blue
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 17))
            Text(status.uppercased()).font(.system(size: 12, weight: .semibold)).tracking(1.6).foregroundStyle(color)
        }
    }
}

/// A 38 pt icon in a soft circle, leading a card's title.
struct IconDisc: View {
    let systemImage: String
    var body: some View {
        Image(systemName: systemImage).font(.system(size: 16, weight: .regular))
            .frame(width: 38, height: 38)
            .background(Color.white.opacity(0.08), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Small uppercase label above a heading ("YOUR LIBRARY · 128 VIDEOS").
struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 12, weight: .semibold))
            .tracking(2.2)
            .foregroundStyle(Theme.secondary)
    }
}

/// A filter or token chip, 44 pt tall.
struct Chip: View {
    let title: String
    var selected = false
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                if let systemImage { Image(systemName: systemImage).font(.system(size: 12, weight: .bold)) }
            }
            .font(.system(size: 15, weight: .medium))
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(selected ? Theme.brand : Theme.pill, in: Capsule())
            .foregroundStyle(selected ? Theme.ground : Theme.brand)
        }
        .buttonStyle(.plain)
    }
}

/// 48 pt round glass button with an icon.
struct CircleIconButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 48, height: 48)
                .background(Color.black.opacity(0.45), in: Circle())
                .overlay(Circle().strokeBorder(Color.white.opacity(0.12)))
                .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Small dark badge, e.g. a duration over a thumbnail.
struct Badge: View {
    let text: String
    var inverted = false
    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: inverted ? .bold : .semibold))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(inverted ? Color.white : Color.black.opacity(0.55), in: Capsule())
            .foregroundStyle(inverted ? Color.black : Color.white)
    }
}

/// Async thumbnail for a media file.
struct ThumbnailView: View {
    let url: URL?
    var seconds: Double = 0.5
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else {
                Image(systemName: "film").foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task(id: "\(url?.path ?? "")#\(seconds)") {
            guard let url else { return }
            image = await Thumbnails.image(for: url, at: seconds)
        }
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .medium))
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(Theme.brand.opacity(isEnabled ? 1 : 0.35), in: Capsule())
            .foregroundStyle(Theme.ground)
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

/// Small rounded label used for statuses and stats.
struct Pill: View {
    let text: String
    var systemImage: String?
    var tint: Color = Theme.brand

    var body: some View {
        Label {
            Text(text)
        } icon: {
            if let systemImage { Image(systemName: systemImage) }
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.14), in: Capsule())
        .foregroundStyle(tint)
    }
}

/// Picks or creates a folder name for organizing cuts.
struct FolderPicker: View {
    @Binding var folder: String?
    let existing: [String]
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        Menu {
            Button("None") { folder = nil }
            ForEach(existing, id: \.self) { name in
                Button(name) { folder = name }
            }
            Divider()
            Button("New Folder…", systemImage: "folder.badge.plus") { naming = true }
        } label: {
            HStack {
                Text("Folder").foregroundStyle(.primary)
                Spacer()
                Text(folder ?? "None").foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
        }
        .alert("New Folder", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Create") {
                let trimmed = newName.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { folder = trimmed }
                newName = ""
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
    }
}

extension View {
    /// `.navigationBarTitleDisplayMode(.inline)` on iOS, nothing on macOS.
    func inlineTitle() -> some View {
        #if os(iOS)
        return navigationBarTitleDisplayMode(.inline)
        #else
        return self
        #endif
    }
}
