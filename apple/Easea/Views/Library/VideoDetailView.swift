import SwiftUI
import AVKit
import Photos
import EaseaCore

/// One video, full screen: watch it, cut it, share it.
struct VideoDetailView: View {
    @Environment(VideoLibrary.self) private var library
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(Router.self) private var router
    let itemID: String
    var quote: String?
    var quoteTime: Double?

    @State private var player: AVPlayer?
    @State private var playing = false
    @State private var shareURL: URL?
    @State private var preparingShare = false
    @State private var shareError: String?

    private var item: LibraryItem? { LibraryItem.all(library: library, store: store).first { $0.id == itemID } }
    private var project: Project? { item?.projectID.flatMap { store.project($0) } }

    @Environment(AppSettings.self) private var settings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                if let item {
                    preview(item)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(stateText.uppercased()).font(.system(size: 12, weight: .semibold)).tracking(1.6).foregroundStyle(stateColor)
                        Text(title(item)).font(.system(size: 30, weight: .light)).tracking(-0.4).lineLimit(2)
                    }
                    if let quote {
                        GlassCard(glow: Theme.blue, radius: 22) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("YOU SAID\(quoteTime.map { " · AT \($0.clockString)" } ?? "")")
                                    .font(.system(size: 12, weight: .semibold)).tracking(1.4).foregroundStyle(Theme.secondary)
                                Text("“…\(quote)…”").font(.system(size: 15)).lineSpacing(3).foregroundStyle(Theme.tertiary)
                            }
                        }
                    }
                    if project.map({ !($0.status == .ready && $0.edl != nil) && !$0.status.isWorking }) ?? true {
                        styleCard
                    }
                    VStack(spacing: 2) {
                        StatusOrCutButton(item: item)
                        shareButton(item)
                    }
                } else {
                    ContentUnavailableView("This video is gone", systemImage: "film").frame(minHeight: 400)
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(Theme.background)
        .toolbar(.hidden)
        // The hidden navigation bar also turns off the system's swipe back, so bring it back:
        // a rightward swipe that starts at the left edge closes the video.
        .simultaneousGesture(
            DragGesture(minimumDistance: 20)
                .onEnded { drag in
                    if drag.startLocation.x < 40, drag.translation.width > 80,
                       abs(drag.translation.height) < drag.translation.width { close() }
                }
        )
        .onDisappear { player?.pause() }
    }

    /// Back to where the video was opened from. Pops the library stack directly, since the
    /// environment's dismiss doesn't reliably pop a path-driven stack with its bar hidden.
    private func close() {
        player?.pause()
        if !router.libraryPath.isEmpty {
            router.libraryPath.removeLast()
        } else {
            dismiss()
        }
    }

    private var header: some View {
        HStack {
            Button { close() } label: {
                Image(systemName: "xmark").font(.system(size: 19, weight: .light))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("Close")
            Spacer()
            if let item {
                Text(item.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    .font(.system(size: 16)).foregroundStyle(Theme.tertiary)
            }
            Spacer()
            HStack(spacing: 0) {
                if let item, let photo = item.photoID {
                    Button { toggleFavorite(photo, on: !item.isFavorite) } label: {
                        Image(systemName: item.isFavorite ? "heart.fill" : "heart").font(.system(size: 19, weight: .light))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.isFavorite ? "Remove from favorites" : "Add to favorites")
                }
                if let project {
                    Menu {
                        if project.status == .ready, project.edl != nil {
                            Button("Re-edit from scratch", systemImage: "wand.and.stars") { reEdit(project) }
                        }
                        Button("Delete edit", systemImage: "trash", role: .destructive) { store.delete([project.id]) }
                    } label: {
                        Image(systemName: "ellipsis").font(.system(size: 18, weight: .light)).frame(width: 44, height: 44)
                    }
                    .menuStyle(.button).buttonStyle(.plain)
                    .accessibilityLabel("More options")
                }
            }
            .frame(minWidth: 44)
        }
        .frame(height: 44)
        .padding(.top, 8)
    }

    private func preview(_ item: LibraryItem) -> some View {
        ZStack {
            if playing, let player {
                VideoPlayer(player: player)
            } else {
                LibraryThumb(item: item, side: 1200)
                    .overlay(RadialGradient(colors: [Theme.blue.opacity(0.15), .clear], center: .center, startRadius: 0, endRadius: 220))
                    .overlay(Color.black.opacity(0.15))
                Button { Task { await play(item) } } label: {
                    Image(systemName: "play.fill").font(.system(size: 24))
                        .frame(width: 72, height: 72)
                        .background(Color.white.opacity(0.12), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.25)))
                        .foregroundStyle(Theme.brand)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play video")
                Badge(text: item.duration.clockString).padding(14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
        .frame(height: playing ? 420 : 240)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .animation(.easeInOut(duration: 0.3), value: playing)
    }

    /// Tight / Natural / Relaxed as three segmented bars.
    private var styleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Editing style").font(.system(size: 15))
                Spacer()
                Text(settings.pace.label.uppercased()).font(.system(size: 12, weight: .semibold)).tracking(1.4).foregroundStyle(Theme.green)
            }
            HStack(spacing: 6) {
                ForEach(EditPace.allCases, id: \.self) { pace in
                    let on = settings.pace == pace
                    Button { settings.pace = pace } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            Capsule().fill(on ? Theme.brand : Theme.pill).frame(height: 4)
                            Text(pace.label).font(.system(size: 14, weight: on ? .medium : .regular))
                                .foregroundStyle(on ? Theme.brand : Theme.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    @Environment(CutQueue.self) private var queue

    private func reEdit(_ project: Project) { queue.askClaudeAgain(project.id) }

    private var stateColor: Color {
        guard let p = project else { return Theme.blue }
        switch p.status {
        case .ready where p.edl != nil: return Theme.green
        case .failed: return Theme.amber
        default: return Theme.blue
        }
    }

    private var stateText: String {
        guard let p = project else { return "Not cut yet" }
        switch p.status {
        case .ready where p.edl != nil: return "Edited"
        case .queued, .processing: return "Cutting"
        case .failed: return "Couldn't cut"
        default: return "Not cut yet"
        }
    }

    private func title(_ item: LibraryItem) -> String {
        if let p = project, !p.title.isEmpty, !p.title.hasPrefix(ProjectStore.defaultTitle(date: p.createdAt)) { return p.title }
        let day = Calendar.current.isDateInToday(item.date) ? "Today" : item.date.formatted(.dateTime.weekday(.wide))
        return "\(day), \(item.date.formatted(.dateTime.hour().minute()))"
    }

    /// Unfilled, low-key: shares the edit when there is one, else the original video.
    @ViewBuilder private func shareButton(_ item: LibraryItem) -> some View {
        if let shareURL {
            ShareLink(item: shareURL) {
                Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.tertiary)
        } else {
            Button { Task { await prepareShare(item) } } label: {
                Label(preparingShare ? "Getting it ready…" : "Share", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.tertiary)
            .disabled(preparingShare)
            .alert("Couldn't share", isPresented: Binding(get: { shareError != nil }, set: { if !$0 { shareError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(shareError ?? "") }
        }
    }

    private func prepareShare(_ item: LibraryItem) async {
        preparingShare = true
        defer { preparingShare = false }
        do {
            if let p = project, p.status == .ready, p.edl != nil {
                shareURL = try await Exporter.export(project: p, sourceURLs: store.sourceURLs(for: p)) { _ in }
                QualityReporter.send("export", project: p)
            } else if let photo = item.photoID {
                shareURL = try await library.exportFile(photo)
            } else if let p = project {
                shareURL = store.sourceURLs(for: p).first
            }
        } catch {
            shareError = error.localizedDescription
        }
    }

    private func play(_ item: LibraryItem) async {
        if player == nil {
            if let photo = item.photoID, let playerItem = await library.playerItem(photo) {
                player = AVPlayer(playerItem: playerItem)
            } else if let p = project, let url = store.sourceURLs(for: p).first {
                player = AVPlayer(url: url)
            }
        }
        if let quoteTime { await player?.seek(to: CMTime(seconds: max(0, quoteTime - 1), preferredTimescale: 600)) }
        playing = player != nil
        player?.play()
    }

    private func toggleFavorite(_ photo: String, on: Bool) {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [photo], options: nil).firstObject else { return }
        PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest(for: asset).isFavorite = on
        }
    }
}
