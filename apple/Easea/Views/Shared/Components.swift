import SwiftUI
import EaseaCore

/// Black, Orbit-style look: white for what matters, translucent white for everything else.
enum Theme {
    static let brand = Color.white
    static let ink = Color.white
    static let secondary = Color.white.opacity(0.6)
    static let tertiary = Color.white.opacity(0.45)
    static let surface = Color.white.opacity(0.06)
    static let hairline = Color.white.opacity(0.09)
    static let tones: [Color] = [Color(white: 0.15), Color(red: 0.12, green: 0.15, blue: 0.19),
                                 Color(red: 0.18, green: 0.15, blue: 0.13), Color(red: 0.12, green: 0.17, blue: 0.14)]

    static var background: some View { Color.black.ignoresSafeArea() }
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
                if let systemImage { Image(systemName: systemImage).font(.system(size: 13, weight: .bold)) }
            }
            .font(.system(size: 15, weight: selected ? .semibold : .medium))
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(selected ? Color.white : Color.white.opacity(0.04), in: Capsule())
            .overlay(Capsule().strokeBorder(selected ? Color.white : Color.white.opacity(0.1)))
            .foregroundStyle(selected ? Color.black : Color.white.opacity(0.85))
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
            .font(.system(size: 17, weight: .semibold))
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color.white.opacity(isEnabled ? 1 : 0.35), in: Capsule())
            .foregroundStyle(.black)
            .shadow(color: .white.opacity(isEnabled ? 0.25 : 0), radius: 20, y: 8)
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
