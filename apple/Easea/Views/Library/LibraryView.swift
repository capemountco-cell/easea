import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import EaseaCore

/// One video on the Library screen: from Photos (maybe already edited) or imported from Files.
struct LibraryItem: Identifiable, Hashable {
    let id: String
    let date: Date
    let duration: Double
    let isFavorite: Bool
    let photoID: String?
    let projectID: UUID?
}

/// Where the Library stack can go.
enum LibraryRoute: Hashable {
    case video(String, quote: String? = nil, at: Double? = nil)
    case edit(UUID)
}

extension LibraryItem {
    /// Photos videos (linked to their edit when there is one) plus videos imported from Files, newest first.
    @MainActor
    static func all(library: VideoLibrary, store: ProjectStore) -> [LibraryItem] {
        let byPhoto = Dictionary(store.projects.compactMap { p in p.photoAssetID.map { ($0, p.id) } }, uniquingKeysWith: { a, _ in a })
        var items = library.videos.map {
            LibraryItem(id: $0.id, date: $0.date, duration: $0.duration, isFavorite: $0.isFavorite, photoID: $0.id, projectID: byPhoto[$0.id])
        }
        items += store.projects.filter { $0.photoAssetID == nil }.map {
            LibraryItem(id: $0.id.uuidString, date: $0.createdAt, duration: $0.footageDuration, isFavorite: false, photoID: nil, projectID: $0.id)
        }
        return items.sorted { $0.date > $1.date }
    }
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all = "All", notCut = "Not cut yet", edited = "Edited", favorites = "Favorites"
    var id: String { rawValue }
}

/// The home screen: the person's videos, newest first, ready to cut.
struct LibraryView: View {
    @Environment(VideoLibrary.self) private var library
    @Environment(ProjectStore.self) private var store
    @Environment(CutQueue.self) private var queue
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router
    @State private var filter: LibraryFilter = .all
    @State private var selecting = false
    @State private var selection: [String] = []
    @State private var importing = false
    @State private var message: String?
    @State private var working = false

    private var items: [LibraryItem] { LibraryItem.all(library: library, store: store) }

    private func filtered(_ items: [LibraryItem]) -> [LibraryItem] {
        switch filter {
        case .all: items
        case .notCut: items.filter { !isEdited($0) }
        case .edited: items.filter(isEdited)
        case .favorites: items.filter(\.isFavorite)
        }
    }

    private func isEdited(_ item: LibraryItem) -> Bool {
        guard let id = item.projectID, let p = store.project(id) else { return false }
        return p.status == .ready && p.edl != nil
    }

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.libraryPath) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    Text("Your library · \(items.count) video\(items.count == 1 ? "" : "s")")
                        .font(.system(size: 14)).foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity)
                    if library.access == .unknown || library.access == .denied {
                        accessCard
                    }
                    if selecting { selectCount } else { filters }
                    let list = filtered(items)
                    if let newest = list.first, !selecting {
                        hero(newest)
                        if filter == .all { stats }
                    }
                    ForEach(groups(selecting ? list : Array(list.dropFirst())), id: \.title) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.tertiary)
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                                ForEach(group.items) { tile($0) }
                            }
                        }
                        .padding(.top, 6)
                    }
                    if list.isEmpty, library.access != .unknown {
                        Text(filter == .all ? "No videos yet. Tap + to import some." : "Nothing here yet.")
                            .foregroundStyle(Theme.secondary)
                            .frame(maxWidth: .infinity, minHeight: 120)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, selecting ? 220 : 120)
            }
            .scrollIndicators(.hidden)
            .background(Theme.background)
            .toolbar(.hidden)
            .overlay(alignment: .bottom) { if selecting { selectSheet } }
            .navigationDestination(for: LibraryRoute.self) { route in
                switch route {
                case .video(let id, let quote, let at): VideoDetailView(itemID: id, quote: quote, quoteTime: at)
                case .edit(let id): ProjectDetailView(id: id)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await importFiles(urls) } }
        }
        .alert("Couldn't do that", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(message ?? "") }
    }

    // MARK: - Pieces

    private var header: some View {
        ZStack {
            Text("VIDMATE").font(.system(size: 19, weight: .light)).tracking(6)
            HStack {
                if selecting {
                    Button("Cancel") { selecting = false; selection = [] }
                        .font(.system(size: 16)).frame(minHeight: 44).buttonStyle(.plain)
                } else {
                    Button { router.tab = .search } label: {
                        Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .light))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Search your videos")
                }
                Spacer()
                if selecting {
                    Button("All") { selection = Array(filtered(items).prefix(10).map(\.id)) }
                        .font(.system(size: 16, weight: .medium)).foregroundStyle(Theme.blue)
                        .frame(minHeight: 44).buttonStyle(.plain)
                } else {
                    Menu {
                        Button("Import from Files", systemImage: "folder") { importing = true }
                        if !items.isEmpty {
                            Button("Select videos to cut", systemImage: "checkmark.circle") { selecting = true; selection = [] }
                        }
                    } label: {
                        Image(systemName: "plus").font(.system(size: 17, weight: .regular))
                            .frame(width: 44, height: 44)
                            .overlay(Circle().strokeBorder(Theme.brand.opacity(0.8), lineWidth: 1.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add or select videos")
                }
            }
        }
        .frame(height: 48)
    }

    private var selectCount: some View {
        HStack(alignment: .lastTextBaseline, spacing: 10) {
            Text("\(selection.count)").font(.system(size: 56, weight: .ultraLight)).contentTransition(.numericText())
            VStack(alignment: .leading, spacing: 2) {
                Text("selected").font(.system(size: 16))
                Text("UP TO 10 AT ONCE").font(.system(size: 11, weight: .semibold)).tracking(1.4).foregroundStyle(Theme.secondary)
            }
        }
        .animation(.default, value: selection.count)
    }

    /// This week's edits and how much footage they cut out.
    private var stats: some View {
        let weekAgo = Date().addingTimeInterval(-7 * 86_400)
        let done = store.projects.filter { $0.status == .ready && $0.edl != nil && $0.createdAt > weekAgo }
        let removed = done.reduce(0.0) { $0 + max(0, $1.footageDuration - ($1.edl?.duration ?? $1.footageDuration)) }
        return HStack(spacing: 12) {
            GlassCard(glow: Theme.green, radius: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    StatusTitle(title: "Edited", status: "This week", color: Theme.green)
                    Text("\(done.count)").font(.system(size: 44, weight: .ultraLight))
                }
            }
            GlassCard(glow: Theme.amber, radius: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    StatusTitle(title: "Cut out", status: "This week", color: Theme.amber)
                    durationNumeral(removed)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func durationNumeral(_ seconds: Double) -> Text {
        let big = Font.system(size: 44, weight: .ultraLight), small = Font.system(size: 20, weight: .light)
        let s = Int(seconds.rounded())
        if s >= 3600 { return Text("\(s / 3600)").font(big) + Text("h ").font(small) + Text("\(s % 3600 / 60)").font(big) + Text("m").font(small) }
        if s >= 60 { return Text("\(s / 60)").font(big) + Text("m ").font(small) + Text("\(s % 60)").font(big) + Text("s").font(small) }
        return Text("\(s)").font(big) + Text("s").font(small)
    }

    private var accessCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(library.access == .denied ? "Vidmate can't see your videos" : "Show your videos here")
                .font(.system(size: 20, weight: .light))
            Text(library.access == .denied
                 ? "Allow access to your videos in Settings, or import videos with the + button."
                 : "Your latest videos appear here, newest first, ready to cut.")
                .foregroundStyle(Theme.secondary)
            Button(library.access == .denied ? "Open Settings" : "Show my videos") {
                if library.access == .denied { openSettings() } else { Task { await library.requestAccess() } }
            }
            .buttonStyle(PrimaryButtonStyle())
        }
        .padding(20)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(LibraryFilter.allCases) { f in
                    Chip(title: f.rawValue, selected: filter == f) { filter = f }
                }
            }
            .padding(.horizontal, 18)
        }
        .scrollIndicators(.hidden)
        .padding(.horizontal, -18)
    }

    private func hero(_ item: LibraryItem) -> some View {
        let edited = isEdited(item)
        return GlassCard(glow: edited ? Theme.green : Theme.blue, radius: 26) {
            VStack(alignment: .leading, spacing: 16) {
                NavigationLink(value: LibraryRoute.video(item.id)) {
                    HStack(spacing: 12) {
                        IconDisc(systemImage: "video")
                        StatusTitle(title: "Newest video", status: heroStatus(item), color: edited ? Theme.green : Theme.blue)
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 15, weight: .light)).foregroundStyle(Theme.brand.opacity(0.7))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HStack(alignment: .bottom, spacing: 16) {
                    NavigationLink(value: LibraryRoute.video(item.id)) {
                        LibraryThumb(item: item, side: 400)
                            .frame(width: 96, height: 128)
                            .overlay(alignment: .bottomLeading) { Badge(text: item.duration.clockString).padding(8) }
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.date.formatted(.dateTime.hour(.defaultDigits(amPM: .omitted)).minute()))
                            .font(.system(size: 56, weight: .ultraLight)).tracking(-1)
                            .minimumScaleFactor(0.6).lineLimit(1)
                        Text(item.date.formatted(.relative(presentation: .named)).capitalized)
                            .font(.system(size: 14)).foregroundStyle(Theme.secondary)
                    }
                }
                StatusOrCutButton(item: item)
            }
        }
    }

    private func heroStatus(_ item: LibraryItem) -> String {
        guard let id = item.projectID, let p = store.project(id) else { return "Ready to cut" }
        switch p.status {
        case .ready where p.edl != nil: return "Edited"
        case .queued: return "Waiting to cut"
        case .processing: return "Cutting · \(Int(p.progress * 100))%"
        default: return "Ready to cut"
        }
    }

    private func tile(_ item: LibraryItem) -> some View {
        let selected = selection.contains(item.id)
        let content = ZStack {
            LibraryThumb(item: item, side: 360)
            Badge(text: item.duration.clockString).padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            if selecting {
                ZStack {
                    Circle().fill(selected ? Theme.brand : Color.black.opacity(0.35))
                    Circle().strokeBorder(Theme.brand, lineWidth: 1.5)
                    if selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.ground) }
                }
                .frame(width: 26, height: 26).padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            } else if isEdited(item) {
                Circle().fill(Theme.green).frame(width: 10, height: 10)
                    .shadow(color: Theme.green, radius: 5)
                    .padding(9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            } else if let status = tileStatus(item) {
                Badge(text: status).padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .aspectRatio(3 / 4, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
            .strokeBorder(selected ? Theme.brand : .clear, lineWidth: 2))
        .accessibilityLabel("Video from \(item.date.formatted(date: .abbreviated, time: .shortened)), \(item.duration.clockString)\(tileStatus(item).map { ", \($0)" } ?? "")")

        return Group {
            if selecting {
                Button { toggle(item) } label: { content }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            } else {
                NavigationLink(value: LibraryRoute.video(item.id)) { content }.buttonStyle(.plain)
                    .contextMenu { Button("Select", systemImage: "checkmark.circle") { selecting = true; selection = [item.id] } }
            }
        }
    }

    private func tileStatus(_ item: LibraryItem) -> String? {
        guard let id = item.projectID, let p = store.project(id) else { return nil }
        switch p.status {
        case .ready where p.edl != nil: return "Edited"
        case .queued: return "Waiting"
        case .processing: return "\(Int(p.progress * 100))%"
        default: return nil
        }
    }

    private func toggle(_ item: LibraryItem) {
        if let i = selection.firstIndex(of: item.id) { selection.remove(at: i) }
        else if selection.count < 10 { selection.append(item.id) }
    }

    private var selectSheet: some View {
        @Bindable var settings = settings
        return VStack(spacing: 14) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Overlap audio").font(.system(size: 16))
                    Text("Smooth sound between cuts").font(.system(size: 14)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Toggle("Overlap audio", isOn: $settings.defaultOverlapAudio)
                    .labelsHidden()
                    .tint(Theme.blue)
                    .accessibilityLabel("Overlap audio between cuts")
            }
            .frame(minHeight: 52)
            Button(working ? "Starting…" : "Cut \(selection.count) video\(selection.count == 1 ? "" : "s")") {
                Task { await cutSelection() }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(selection.isEmpty || working)
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 34)
        .background(Theme.card, in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
        .ignoresSafeArea(edges: .bottom)
    }

    // MARK: - Actions

    private func cutSelection() async {
        working = true
        defer { working = false }
        let chosen = items.filter { selection.contains($0.id) }
        do {
            _ = try await Cutter.cut(chosen, library: library, store: store, queue: queue, settings: settings)
            selecting = false; selection = []
        } catch {
            message = error.localizedDescription
        }
    }

    /// Imported files become projects, ready to cut from the library.
    private func importFiles(_ urls: [URL]) async {
        for url in urls.prefix(10) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do { _ = try await store.createProject(media: [url], moveFiles: false) }
            catch { message = error.localizedDescription }
        }
    }

    private func openSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") { NSWorkspace.shared.open(url) }
        #endif
    }

    private struct Group_: Hashable { let title: String; let items: [LibraryItem] }

    private func groups(_ items: [LibraryItem]) -> [Group_] {
        let cal = Calendar.current
        var out: [Group_] = []
        for item in items {
            let title: String
            if cal.isDateInToday(item.date) { title = "Earlier today" }
            else if cal.isDateInYesterday(item.date) { title = "Yesterday" }
            else { title = item.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) }
            if let last = out.last, last.title == title { out[out.count - 1] = Group_(title: title, items: last.items + [item]) }
            else { out.append(Group_(title: title, items: [item])) }
        }
        return out
    }
}

/// Thumbnail for a library item, from Photos or from the imported file.
struct LibraryThumb: View {
    @Environment(VideoLibrary.self) private var library
    @Environment(ProjectStore.self) private var store
    let item: LibraryItem
    var side: CGFloat = 480
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.tones[abs(item.id.hashValue) % Theme.tones.count])
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            } else if item.photoID == nil, let id = item.projectID, let p = store.project(id) {
                ThumbnailView(url: store.sourceURLs(for: p).first)
            }
        }
        .clipped()
        .task(id: item.id) {
            if let photo = item.photoID { image = await library.thumbnail(photo, side: side) }
        }
    }
}

/// "Cut it" when a video has no edit yet, otherwise its state ("Cutting 40%", "Open edit").
struct StatusOrCutButton: View {
    @Environment(VideoLibrary.self) private var library
    @Environment(ProjectStore.self) private var store
    @Environment(CutQueue.self) private var queue
    @Environment(AppSettings.self) private var settings
    @Environment(Router.self) private var router
    let item: LibraryItem
    var compact = false
    @State private var starting = false
    @State private var error: String?

    private var project: Project? { item.projectID.flatMap { store.project($0) } }

    var body: some View {
        Group {
            if let p = project, p.status.isWorking {
                VStack(alignment: compact ? .trailing : .leading, spacing: 6) {
                    Text(p.status == .queued ? "Waiting to cut" : "\(p.progressLabel.isEmpty ? "Cutting" : p.progressLabel) · \(Int(p.progress * 100))%")
                        .font(.system(size: 14, weight: .semibold))
                    ProgressView(value: p.progress).tint(Theme.blue).frame(maxWidth: compact ? 120 : .infinity)
                }
            } else if let p = project, p.status == .ready, p.edl != nil {
                button("Open edit") { router.libraryPath.append(.edit(p.id)) }
            } else {
                button(starting ? "Starting…" : (compact ? "Cut it" : (item.projectID == nil && router.libraryPath.isEmpty ? "Cut it" : "Cut this video"))) { Task { await start() } }
                    .disabled(starting)
            }
        }
        .alert("Couldn't start the cut", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private func button(_ title: String, action: @escaping () -> Void) -> some View {
        if compact {
            Button(title, action: action)
                .font(.system(size: 15, weight: .semibold))
                .padding(.horizontal, 22).frame(height: 48)
                .background(Theme.brand, in: Capsule())
                .foregroundStyle(Theme.ground)
                .buttonStyle(.plain)
        } else {
            Button(title, action: action).buttonStyle(PrimaryButtonStyle())
        }
    }

    private func start() async {
        starting = true
        defer { starting = false }
        do { _ = try await Cutter.cut([item], library: library, store: store, queue: queue, settings: settings) }
        catch { self.error = error.localizedDescription }
    }
}

/// Starts cuts for library items: copies Photos videos into projects (once) and queues them.
@MainActor
enum Cutter {
    static func cut(_ items: [LibraryItem], library: VideoLibrary, store: ProjectStore, queue: CutQueue, settings: AppSettings) async throws -> [UUID] {
        var ids: [UUID] = []
        for item in items.prefix(10) {
            if let id = item.projectID, let p = store.project(id) {
                if !p.status.isWorking && !(p.status == .ready && p.edl != nil) { ids.append(id) }
                continue
            }
            guard let photo = item.photoID else { continue }
            let file = try await library.exportFile(photo)
            let project = try await store.createProject(media: [file], moveFiles: true)
            store.mutate(project.id) {
                $0.photoAssetID = photo
                $0.overlapAudio = settings.defaultOverlapAudio
                $0.createdAt = item.date
            }
            ids.append(project.id)
        }
        queue.enqueue(ids)
        return ids
    }
}
