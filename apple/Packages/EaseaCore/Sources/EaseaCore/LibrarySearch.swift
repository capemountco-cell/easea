import Foundation

/// "Search anything you said": a query like `hydration drink last week under 1 min` becomes filters
/// (a date range, a length) plus words to find in what was said.
public struct LibraryQuery: Equatable, Sendable {
    public var phrase: String = ""
    public var dates: DateInterval?
    public var datesLabel: String?
    public var maxDuration: Double?
    public var minDuration: Double?

    public var isEmpty: Bool { phrase.isEmpty && dates == nil && maxDuration == nil && minDuration == nil }

    public init() {}

    static let stopWords: Set<String> = ["the", "a", "an", "of", "in", "on", "at", "my", "video", "videos", "clip", "clips",
                                         "where", "i", "said", "say", "about", "with", "from", "that", "talk", "talked", "mention", "mentioned"]

    /// Reads dates ("today", "yesterday", "this week", "last week", "this month", "last month", a month name)
    /// and lengths ("under 1 min", "over 30 sec", "short", "long"); the rest is what was said.
    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> LibraryQuery {
        var q = LibraryQuery()
        var words = text.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        func take(_ phrase: [String]) -> Bool {
            guard phrase.count <= words.count else { return false }
            for i in 0...(words.count - phrase.count) where Array(words[i..<(i + phrase.count)]) == phrase {
                words.removeSubrange(i..<(i + phrase.count)); return true
            }
            return false
        }
        let day = calendar.startOfDay(for: now)
        func interval(_ start: Date, days: Int) -> DateInterval { DateInterval(start: start, duration: Double(days) * 86_400) }
        let fmt = DateFormatter(); fmt.locale = Locale(identifier: "en_US_POSIX"); fmt.dateFormat = "MMM d"; fmt.calendar = calendar; fmt.timeZone = calendar.timeZone
        func label(_ i: DateInterval) -> String {
            let end = i.end.addingTimeInterval(-1)
            return calendar.isDate(i.start, inSameDayAs: end) ? fmt.string(from: i.start) : "\(fmt.string(from: i.start))–\(fmt.string(from: end).split(separator: " ").last.map(String.init) ?? "")"
        }
        if take(["today"]) { q.dates = interval(day, days: 1); q.datesLabel = "Today" }
        else if take(["yesterday"]) { q.dates = interval(day.addingTimeInterval(-86_400), days: 1); q.datesLabel = "Yesterday" }
        else if take(["last", "week"]) || take(["past", "week"]) {
            let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now)!.start
            q.dates = interval(calendar.date(byAdding: .day, value: -7, to: thisWeek)!, days: 7); q.datesLabel = label(q.dates!)
        } else if take(["this", "week"]) {
            let start = calendar.dateInterval(of: .weekOfYear, for: now)!.start
            q.dates = DateInterval(start: start, end: max(start, now)); q.datesLabel = "This week"
        } else if take(["last", "month"]) {
            let thisMonth = calendar.dateInterval(of: .month, for: now)!.start
            let start = calendar.date(byAdding: .month, value: -1, to: thisMonth)!
            q.dates = DateInterval(start: start, end: thisMonth); q.datesLabel = label(q.dates!)
        } else if take(["this", "month"]) {
            q.dates = DateInterval(start: calendar.dateInterval(of: .month, for: now)!.start, end: now); q.datesLabel = "This month"
        } else {
            let months = fmt.monthSymbols.map { $0.lowercased() }, short = fmt.shortMonthSymbols.map { $0.lowercased() }
            if let w = words.first(where: { months.contains($0) || short.contains($0) }),
               let m = months.firstIndex(of: w) ?? short.firstIndex(of: w) {
                words.removeAll { $0 == w }
                var comps = calendar.dateComponents([.year], from: now); comps.month = m + 1; comps.day = 1
                var start = calendar.date(from: comps)!
                if start > now { start = calendar.date(byAdding: .year, value: -1, to: start)! }
                q.dates = calendar.dateInterval(of: .month, for: start); q.datesLabel = fmt.monthSymbols[m]
            }
        }
        // Lengths: "under 1 min", "over 30 sec", "short", "long".
        for (i, w) in words.enumerated() where (w == "under" || w == "over" || w == "less" || w == "more") && i + 1 < words.count {
            var j = i + 1
            if words[j] == "than", j + 1 < words.count { j += 1 }
            guard let n = Double(words[j]) else { continue }
            let unit = j + 1 < words.count ? words[j + 1] : "min"
            let seconds = unit.hasPrefix("s") ? n : n * 60
            if w == "under" || w == "less" { q.maxDuration = seconds } else { q.minDuration = seconds }
            words.removeSubrange(i...min(words.count - 1, j + (j + 1 < words.count && (unit.hasPrefix("s") || unit.hasPrefix("m")) ? 1 : 0)))
            break
        }
        if take(["short"]) { q.maxDuration = 60 }
        if take(["long"]) { q.minDuration = 180 }
        q.phrase = words.filter { !stopWords.contains($0) }.joined(separator: " ")
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        return q
    }

    /// Where the phrase was said: the first run of words matching it in order (each word allowing a
    /// longer form, "drink" / "drinks"), or failing that the first place its rarest word appears.
    public func firstMatch(in words: [Word]) -> Int? {
        let terms = phrase.split(separator: " ").map { $0.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } }.filter { !$0.isEmpty }
        guard !terms.isEmpty, words.count >= terms.count else { return nil }
        let norm = words.map(\.normalized)
        func same(_ w: String, _ t: String) -> Bool { w == t || (t.count >= 3 && w.hasPrefix(t)) }
        for i in 0...(norm.count - terms.count) where zip(norm[i..<(i + terms.count)], terms).allSatisfy({ same($0, $1) }) { return i }
        guard terms.allSatisfy({ t in norm.contains { same($0, t) } }) else { return nil }
        let rarest = terms.max { $0.count < $1.count }!
        return norm.firstIndex { same($0, rarest) }
    }

    /// A few words either side of a match, for the result card.
    public func snippet(in words: [Word], at index: Int) -> (before: String, hit: String, after: String) {
        let n = max(1, phrase.split(separator: " ").count)
        let hitEnd = min(words.count, index + n)
        let before = words[max(0, index - 4)..<index].map(\.text).joined(separator: " ")
        let hit = words[index..<hitEnd].map(\.text).joined(separator: " ")
        let after = words[hitEnd..<min(words.count, hitEnd + 4)].map(\.text).joined(separator: " ")
        return (before, hit, after)
    }
}
