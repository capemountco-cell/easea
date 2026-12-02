import SwiftUI
import AVKit
import Photos
import EaseaCore

/// One video, full screen: watch it, cut it, share it.
struct VideoDetailView: View {
    @Environment(VideoLibrary.self) private var library
    @Environment(ProjectStore.self) private var store
    @Environment(\.dismiss) private var dismiss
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

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            if let item {
                Group {
                    if playing, let player {
                        VideoPlayer(player: player)
                    } else {
                        LibraryThumb(item: item, side: 1400)
                            .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.22),
                                                            .init(color: .black.opacity(0.55), location: 0.48), .init(color: .black.opacity(0.96), location: 0.7),
                                                            .init(color: .black, location: 1)], startPoint: .top, endPoint: .bottom))
                    }
                }
                .ignoresSafeArea()

                if !playing {
                    Button { Task { await play(item) } } label: {
                        Image(systemName: "play.fill").font(.system(size: 30))
                            .frame(width: 80, height: 80)
                            .background(Color.white.opacity(0.14), in: Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.2)))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Play video")
                    .frame(maxHeight: .infinity, alignment: .center)
                    .padding(.bottom, 220)
                }

                bottom(item)
            } else {
                ContentUnavailableView("This video is gone", systemImage: "film")
            }
        }
        .overlay(alignment: .top) { header }
        .toolbar(.hidden)
        .onDisappear { player?.pause() }
    }

    private var header: some View {
        HStack {
            CircleIconButton(systemImage: "chevron.left", label: "Back") { dismiss() }
            Spacer()
            if let item, let photo = item.photoID {
                CircleIconButton(systemImage: item.isFavorite ? "heart.fill" : "heart",
                                 label: item.isFavorite ? "Remove from favorites" : "Add to favorites") {
                    toggleFavorite(photo, on: !item.isFavorite)
                }
            }
            if let project {
                Menu {
                    if project.status == .ready, project.edl != nil {
                        Button("Re-edit from scratch", systemImage: "wand.and.stars") { reEdit(project) }
                    }
                    Button("Delete edit", systemImage: "trash", role: .destructive) { store.delete([project.id]) }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold))
                        .frame(width: 48, height: 48)
                        .background(Color.black.opacity(0.45), in: Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.12)))
                        .foregroundStyle(.white)
                }
                .menuStyle(.button).buttonStyle(.plain)
                .accessibilityLabel("More options")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    @Environment(CutQueue.self) private var queue

    private func reEdit(_ project: Project) { queue.askClaudeAgain(project.id) }

    private func bottom(_ item: LibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow(text: "\(item.date.formatted(.dateTime.month(.abbreviated).day())) · \(item.duration.clockString) · \(stateText)")
                .foregroundStyle(Color.white.opacity(0.7))
            (Text(titleLine1(item)) + Text("\n" + titleLine2(item)).foregroundColor(Color.white.opacity(0.5)))
                .font(.system(size: 32, weight: .bold))
                .tracking(-0.7)
                .lineLimit(3)
            if let quote {
                VStack(alignment: .leading, spacing: 8) {
                    Eyebrow(text: "You said\(quoteTime.map { " · at \($0.clockString)" } ?? "")")
                    Text("“…\(quote)…”").font(.system(size: 16)).foregroundStyle(Color.white.opacity(0.9))
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.hairline))
            }
            VStack(spacing: 4) {
                StatusOrCutButton(item: item)
                shareButton(item)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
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

    private func titleLine1(_ item: LibraryItem) -> String {
        if let p = project, !p.title.isEmpty, !p.title.hasPrefix(ProjectStore.defaultTitle(date: p.createdAt)) { return p.title }
        return Calendar.current.isDateInToday(item.date) ? "Today," : item.date.formatted(.dateTime.weekday(.wide)) + ","
    }

    private func titleLine2(_ item: LibraryItem) -> String {
        if let p = project, !p.title.isEmpty, !p.title.hasPrefix(ProjectStore.defaultTitle(date: p.createdAt)) {
            return item.date.formatted(.dateTime.month(.abbreviated).day())
        }
        return item.date.formatted(.dateTime.hour().minute())
    }

    /// Unfilled, low-key: shares the edit when there is one, else the original video.
    @ViewBuilder private func shareButton(_ item: LibraryItem) -> some View {
        if let shareURL {
            ShareLink(item: shareURL) {
                Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.white.opacity(0.8))
        } else {
            Button { Task { await prepareShare(item) } } label: {
                Label(preparingShare ? "Getting it ready…" : "Share", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondary)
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
