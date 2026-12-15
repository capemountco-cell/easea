import SwiftUI
import EaseaCore

/// "Search anything you said": words from your edited videos' speech, plus dates and lengths.
struct SearchView: View {
    @Environment(VideoLibrary.self) private var library
    @Environment(ProjectStore.self) private var store
    @Environment(Router.self) private var router
    @State private var text = ""
    @State private var dropDates = false
    @State private var dropPhrase = false
    @State private var dropLength = false
    @State private var notCutOnly = false
    @State private var shortOnly = false
    @State private var favoritesOnly = false
    @FocusState private var focused: Bool

    private struct Result: Identifiable {
        let item: LibraryItem
        let quote: (before: String, hit: String, after: String)?
        let at: Double?
        var id: String { item.id }
    }

    private var query: LibraryQuery {
        var q = LibraryQuery.parse(text)
        if dropDates { q.dates = nil; q.datesLabel = nil }
        if dropPhrase { q.phrase = "" }
        if dropLength { q.maxDuration = nil; q.minDuration = nil }
        if shortOnly { q.maxDuration = min(q.maxDuration ?? 60, 60) }
        return q
    }

    private var results: [Result] {
        let q = query
        guard !q.isEmpty || notCutOnly || favoritesOnly else { return [] }
        return LibraryItem.all(library: library, store: store).compactMap { item in
            if let d = q.dates, !d.contains(item.date) { return nil }
            if let m = q.maxDuration, item.duration > m { return nil }
            if let m = q.minDuration, item.duration < m { return nil }
            if favoritesOnly, !item.isFavorite { return nil }
            let project = item.projectID.flatMap { store.project($0) }
            if notCutOnly, let p = project, p.status == .ready, p.edl != nil { return nil }
            guard !q.phrase.isEmpty else { return Result(item: item, quote: nil, at: nil) }
            // What was said, in videos that have been listened to.
            for analysis in project?.analyses ?? [] {
                if let i = q.firstMatch(in: analysis.words) {
                    return Result(item: item, quote: q.snippet(in: analysis.words, at: i), at: analysis.words[i].start)
                }
            }
            if let p = project, p.title.localizedCaseInsensitiveContains(q.phrase) { return Result(item: item, quote: nil, at: nil) }
            return nil
        }
    }

    var body: some View {
        let q = query
        let found = results
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .light))
                        TextField("Search anything you said…", text: $text)
                            .textFieldStyle(.plain)
                            .font(.system(size: 16))
                            .foregroundStyle(Theme.brand)
                            .focused($focused)
                            .autocorrectionDisabled()
                            .onChange(of: text) { dropDates = false; dropPhrase = false; dropLength = false }
                        if !text.isEmpty {
                            Button { text = "" } label: {
                                Image(systemName: "xmark").font(.system(size: 15, weight: .bold)).frame(width: 44, height: 44)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear search")
                        }
                    }
                    .foregroundStyle(Theme.secondary)
                    .padding(.leading, 18).padding(.trailing, 6)
                    .frame(height: 52)
                    .background(Theme.field, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(focused ? 0.3 : 0.12)))
                    Button("Cancel") { text = ""; focused = false; router.tab = .library }
                        .font(.system(size: 16))
                        .frame(minHeight: 44)
                        .buttonStyle(.plain)
                }

                if q.datesLabel != nil || !q.phrase.isEmpty || q.maxDuration != nil || q.minDuration != nil {
                    GlassCard(glow: Theme.violet) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            Image(systemName: "tag").font(.system(size: 17, weight: .light))
                            Text("Searching for").font(.system(size: 17, weight: .medium))
                        }
                        FlowRow {
                            if let label = q.datesLabel {
                                Chip(title: label, systemImage: "xmark") { dropDates = true }
                                    .accessibilityLabel("Remove filter: \(label)")
                            }
                            if !q.phrase.isEmpty {
                                Chip(title: "Said “\(q.phrase)”", systemImage: "xmark") { dropPhrase = true }
                                    .accessibilityLabel("Remove filter: said \(q.phrase)")
                            }
                            if let m = q.maxDuration, !shortOnly {
                                Chip(title: "Under \(m.clockString)", systemImage: "xmark") { dropLength = true }
                            }
                            if let m = q.minDuration {
                                Chip(title: "Over \(m.clockString)", systemImage: "xmark") { dropLength = true }
                            }
                        }
                    }
                    }
                }

                if q.isEmpty && !notCutOnly && !favoritesOnly {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Find a video by what you said in it, when you filmed it, or how long it is.")
                            .foregroundStyle(Theme.secondary)
                        Text("Try “hydration drink last week” or “unboxing under 1 min”.")
                            .foregroundStyle(Theme.tertiary)
                    }
                    .font(.system(size: 16))
                } else {
                    (Text("\(found.count) video\(found.count == 1 ? "" : "s") ") + Text(q.phrase.isEmpty ? "found" : "mention it").foregroundColor(Theme.secondary))
                        .font(.system(size: 22, weight: .light))
                    ForEach(found) { r in row(r) }
                    if !q.phrase.isEmpty {
                        Text("Words are found in videos you've cut. Videos you haven't cut yet match by date and length.")
                            .font(.footnote).foregroundStyle(Theme.tertiary)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Narrow it down").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.tertiary)
                    FlowRow {
                        Chip(title: "Not cut yet", selected: notCutOnly) { notCutOnly.toggle() }
                        Chip(title: "Under 1 min", selected: shortOnly) { shortOnly.toggle() }
                        Chip(title: "Favorites", selected: favoritesOnly) { favoritesOnly.toggle() }
                    }
                }
            }
            .padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
        .onAppear { focused = true }
    }

    private func row(_ r: Result) -> some View {
        Button {
            let quote = r.quote.map { "\($0.before) \($0.hit) \($0.after)" }
            router.tab = .library
            router.libraryPath = [.video(r.item.id, quote: quote, at: r.at)]
        } label: {
            HStack(spacing: 14) {
                LibraryThumb(item: r.item, side: 240)
                    .frame(width: 66, height: 88)
                    .overlay(alignment: .bottomLeading) {
                        Text(r.item.duration.clockString).font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 6).frame(height: 20)
                            .background(Color.black.opacity(0.6), in: Capsule()).padding(6)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                VStack(alignment: .leading, spacing: 6) {
                    if let q = r.quote {
                        (Text("“…\(q.before) ") + Text(q.hit).fontWeight(.semibold).foregroundColor(Theme.brand) + Text(" \(q.after)…”"))
                            .font(.system(size: 15)).foregroundStyle(Theme.tertiary)
                            .lineLimit(3)
                    } else {
                        Text(r.item.date.formatted(.dateTime.weekday(.wide).hour().minute())).font(.system(size: 16))
                    }
                    let edited = isEdited(r)
                    Text(edited ? "EDITED" : "NOT CUT YET").font(.system(size: 11, weight: .semibold)).tracking(1.4)
                        .foregroundStyle(edited ? Theme.green : Theme.blue)
                    Text(meta(r)).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 15, weight: .light)).foregroundStyle(Theme.brand.opacity(0.6))
            }
            .padding(12)
            .frame(minHeight: 112)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func meta(_ r: Result) -> String {
        var parts = [r.item.date.formatted(.dateTime.month(.abbreviated).day())]
        if let at = r.at { parts.append("at \(at.clockString)") }
        return parts.joined(separator: " · ")
    }

    private func isEdited(_ r: Result) -> Bool {
        r.item.projectID.flatMap { store.project($0) }.map { $0.status == .ready && $0.edl != nil } ?? false
    }
}

/// Lays chips out in rows that wrap.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { y += row + spacing; x = 0; row = 0 }
            x += size.width + spacing; row = max(row, size.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: min(width, widest), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing; row = max(row, size.height)
        }
    }
}
