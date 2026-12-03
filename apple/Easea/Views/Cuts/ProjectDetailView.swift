import SwiftUI
import PhotosUI
import EaseaCore

/// Shows the right screen for a cut's state: waiting, cutting, ready to edit, or failed.
struct ProjectDetailView: View {
    @Environment(ProjectStore.self) private var store
    let id: UUID

    var body: some View {
        if let project = store.project(id) {
            switch project.status {
            case .ready where project.edl != nil:
                EditorView(project: project).id(project.id)
            case .queued, .processing:
                ProcessingView(project: project)
            case .failed(let message):
                DraftView(project: project, failure: message)
            default:
                DraftView(project: project, failure: nil)
            }
        } else {
            ContentUnavailableView("This cut was deleted", systemImage: "trash")
        }
    }
}

/// "You're free to go. We'll tell you when it's ready."
struct ProcessingView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(CutQueue.self) private var queue
    let project: Project

    @Environment(Router.self) private var router

    var body: some View {
        VStack(spacing: 0) {
            Text("Cutting your video").font(.system(size: 22, weight: .medium)).multilineTextAlignment(.center)
            Text("Retakes, filler words and dead air are coming out. You're free to go; we'll let you know when it's ready.")
                .font(.system(size: 15)).lineSpacing(3).foregroundStyle(Theme.tertiary)
                .multilineTextAlignment(.center).frame(maxWidth: 300)
                .padding(.top, 14)

            ZStack {
                Circle().stroke(Color.white.opacity(0.09), lineWidth: 10)
                Circle().trim(from: 0, to: max(0.02, project.progress))
                    .stroke(Theme.blue, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                ThumbnailView(url: project.sources.first.map { store.url(for: $0, in: project) })
                    .frame(width: 120, height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: .black.opacity(0.6), radius: 30, y: 20)
            }
            .frame(width: 236, height: 236)
            .padding(.top, 48)
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                (Text(project.status == .queued ? "0" : "\(Int(project.progress * 100))").font(.system(size: 52, weight: .ultraLight))
                 + Text("%").font(.system(size: 22, weight: .light)))
                    .contentTransition(.numericText())
                Text(statusLine.uppercased()).font(.system(size: 12, weight: .semibold)).tracking(1.6).foregroundStyle(Theme.blue)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 26)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 24)
            VStack(spacing: 4) {
                Button("Back to library") { router.libraryPath = [] }
                    .buttonStyle(PrimaryButtonStyle())
                Button("Stop cutting") { queue.cancel(project.id) }
                    .font(.system(size: 15)).foregroundStyle(Theme.tertiary)
                    .frame(maxWidth: .infinity, minHeight: 48).buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 24).padding(.top, 40).padding(.bottom, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Theme.ground
                RadialGradient(colors: [Color(red: 0.27, green: 0.55, blue: 0.67).opacity(0.30), .clear], center: UnitPoint(x: 0.5, y: 0.46), startRadius: 0, endRadius: 320)
            }
            .ignoresSafeArea()
        }
        .toolbar(.hidden)
        .animation(.default, value: project.progress)
    }

    private var statusLine: String {
        if project.status == .queued { return "Waiting its turn" }
        return project.progressLabel.isEmpty ? "Listening to your video" : project.progressLabel
    }
}

/// Not cut yet (or failed): add more footage or start the cut.
struct DraftView: View {
    @Environment(ProjectStore.self) private var store
    @Environment(CutQueue.self) private var queue
    let project: Project
    let failure: String?
    @State private var picks: [PhotosPickerItem] = []
    @State private var adding = false

    var body: some View {
        VStack(spacing: 18) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(project.sources) { source in
                        ThumbnailView(url: store.url(for: source, in: project))
                            .frame(width: 90, height: 160)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                            .overlay(alignment: .bottomLeading) {
                                Text(source.duration.clockString).font(.caption2.bold()).foregroundStyle(.white).padding(4)
                            }
                    }
                }
                .padding(.horizontal)
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.red).padding(.horizontal)
            }
            Text("\(project.sources.count) clip\(project.sources.count == 1 ? "" : "s") · \(project.footageDuration.clockString) of footage")
                .foregroundStyle(.secondary)
            PhotosPicker(selection: $picks, maxSelectionCount: 10, matching: .videos) {
                Label(adding ? "Adding…" : "Add more footage", systemImage: "plus")
            }
            .disabled(adding)
            Spacer()
            Button(failure == nil ? "Cut it" : "Try again") {
                queue.enqueue([project.id])
            }
            .buttonStyle(PrimaryButtonStyle())
            .padding()
        }
        .padding(.top)
        .background(Theme.background)
        .navigationTitle(project.title)
        .inlineTitle()
        .onChange(of: picks) { _, items in
            guard !items.isEmpty else { return }
            Task {
                adding = true
                defer { adding = false; picks = [] }
                var urls: [URL] = []
                for item in items {
                    if let movie = try? await item.loadTransferable(type: PickedMovie.self) { urls.append(movie.url) }
                }
                try? await store.appendMedia(urls, to: project.id, moveFiles: true)
            }
        }
    }
}

/// "Your cut is ready" — time saved versus editing by hand.
struct CutReadyView: View {
    let project: Project
    var onContinue: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text("Your cut is ready").font(.headline).padding(.top, 24)
            if let report = project.report {
                VStack(spacing: 8) {
                    Text(report.estimatedTimeSaved.clockString)
                        .font(.system(size: 64, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text("saved vs cutting it yourself").foregroundStyle(.secondary)
                    Text("\(report.footageDuration.clockString) of footage · \(report.trimCount) trims · \(report.finalDuration.clockString) final")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let summary = report.summary {
                        Label(summary, systemImage: "scissors")
                            .font(.footnote)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal)
                            .padding(.top, 4)
                    }
                }
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal)
            }
            Button("Open my edit", action: onContinue)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal)
            Spacer()
        }
        .background(Theme.background)
    }
}
