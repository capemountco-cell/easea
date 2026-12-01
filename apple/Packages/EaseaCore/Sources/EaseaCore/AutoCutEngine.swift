import Foundation

/// Tuning knobs for the automatic first cut.
public struct CutOptions: Codable, Hashable, Sendable {
    /// Audio quieter than this counts as silence.
    public var silenceThreshold: Float = -38
    /// Pauses longer than this get cut down.
    /// Viral UGC keeps pauses up to ~0.7 s (see Benchmark/targets); shorter ones stay whole.
    public var maxPause: Double = 0.65
    /// Breathing room kept before and after speech.
    public var padding: Double = 0.14
    /// Silence always kept either side of speech at a cut, so edits breathe instead of sounding clipped.
    public var breath: Double = 0.13
    /// A gap this long between words starts a new phrase (used for retake detection).
    public var phraseGap: Double = 0.6
    public var removeRetakes = true
    public var removeFillers = true
    /// How many following phrases are searched for a better take.
    public var retakeLookahead = 3
    /// Share of leading words that must match for two phrases to count as takes of the same line.
    public var retakeSimilarity = 0.6
    /// Clips shorter than this are dropped.
    public var minClip: Double = 0.2
    /// Silence at a word's edge at least this long is trimmed (see speechRanges).
    public var silentEdge: Double = 0.25
    /// Lead-in before the very first word of the video.
    public var hookLeadIn: Double = 0.03
    public var fillerWords: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "erm", "er", "ah", "hmm", "mm"]

    public init() {}
}

/// Turns transcripts and loudness into an edit: keeps the last good take of each line,
/// drops fillers, false starts and dead air.
public struct AutoCutEngine: Sendable {
    public var options: CutOptions
    /// Also find false starts by sound (AcousticRetakes) when retake removal is on.
    public var listens = true

    public init(options: CutOptions = CutOptions()) { self.options = options }

    /// A word tagged with the file it came from.
    struct TaggedWord {
        var source: Int
        var word: Word
    }

    struct Phrase {
        var words: [TaggedWord]
        var tokens: [String] { words.map(\.word.normalized).filter { !$0.isEmpty } }
    }

    /// On-device editing with rules: retakes, restarts, fillers and pauses.
    public func makeCut(sources: [SourceAnalysis]) -> (EditDecisionList, CutReport) {
        let (kept, retakes, fillers, heard) = ruleKept(sources)
        return assemble(sources: sources, kept: kept, retakes: retakes, fillers: fillers, rambling: nil, heardCuts: heard)
    }

    /// False starts found by sound, per source.
    func acousticCuts(_ sources: [SourceAnalysis]) -> [[ClosedRange<Double>]] {
        guard options.removeRetakes, listens else { return sources.map { _ in [] } }
        return sources.map { $0.heardRetakes ?? AcousticRetakes.detect($0) }
    }

    /// The words the rules keep in each source, counts of retakes and fillers removed, and the
    /// false starts found by sound (time spans per source).
    func ruleKept(_ sources: [SourceAnalysis]) -> ([[Word]], Int, Int, [[ClosedRange<Double>]]) {
        var retakes = 0
        var fillers = 0

        // 1. Flatten words across sources in recording order and drop fillers.
        var tagged: [TaggedWord] = []
        for (i, source) in sources.enumerated() {
            for word in source.words.sorted(by: { $0.start < $1.start }) {
                if options.removeFillers, options.fillerWords.contains(word.normalized) {
                    fillers += 1
                    continue
                }
                tagged.append(TaggedWord(source: i, word: word))
            }
        }

        // 2. Group into phrases and remove false starts / retakes.
        var phrases = groupPhrases(tagged)
        if options.removeRetakes {
            let (cleaned, removed) = removeRetakes(from: phrases)
            phrases = cleaned
            retakes = removed
        }

        var kept = Array(repeating: [Word](), count: sources.count)
        for w in phrases.flatMap(\.words) { kept[w.source].append(w.word) }
        // 3. False starts found by sound: drop the words heard inside them.
        let heard = acousticCuts(sources)
        for (s, cuts) in heard.enumerated() {
            for cut in cuts {
                let before = kept[s].count
                kept[s].removeAll { Self.inside($0, cut) }
                if kept[s].count < before || !sources[s].words.contains(where: { Self.inside($0, cut) }) { retakes += 1 }
            }
        }
        return (kept, retakes, fillers, heard)
    }

    /// Applies an edit decided elsewhere (the Claude editor): `plan` names the words to drop;
    /// this engine turns the remaining words into tight clips.
    /// `alsoRules`: also remove what the on-device rules flag (retakes, restarts, fillers). The two
    /// editors miss different retakes, so together they catch more.
    public func makeCut(sources: [SourceAnalysis], plan: CutPlan, alsoRules: Bool = false) -> (EditDecisionList, CutReport) {
        var removed = Set<WordRef>()
        var heard: [[ClosedRange<Double>]] = []
        if alsoRules {
            let (ruleWords, _, _, ruleHeard) = ruleKept(sources)
            heard = ruleHeard
            for (s, source) in sources.enumerated() {
                let keptStarts = Set(ruleWords[s].map(\.start))
                for (i, w) in source.words.enumerated() where !keptStarts.contains(w.start) {
                    removed.insert(WordRef(source: s, index: i))
                }
            }
        }
        var retakes = 0, fillers = 0, rambling = 0
        let retakeReasons: Set<String> = ["retake", "false_start", "stumble"]
        func bounds(_ cut: CutPlan.Cut) -> (Int, Int)? {
            guard sources.indices.contains(cut.source) else { return nil }
            let count = sources[cut.source].words.count
            let lo = max(0, min(cut.firstWord, cut.lastWord)), hi = min(count - 1, max(cut.firstWord, cut.lastWord))
            return lo <= hi ? (lo, hi) : nil
        }
        // Other cuts first; then retake cuts from the last to the first, each kept only where the
        // better take it points to survives everything else. Otherwise two editors cutting different
        // copies of a line could remove every copy.
        for cut in plan.cuts where !retakeReasons.contains(cut.reason) {
            guard let (lo, hi) = bounds(cut) else { continue }
            for i in lo...hi { removed.insert(WordRef(source: cut.source, index: i)) }
            if cut.reason == "filler" { fillers += 1 } else if ["rambling", "off_script"].contains(cut.reason) { rambling += 1 } else { retakes += 1 }
        }
        let retakeCuts = plan.cuts.filter { retakeReasons.contains($0.reason) }
            .sorted { ($0.source, max($0.firstWord, $0.lastWord)) > ($1.source, max($1.firstWord, $1.lastWord)) }
        for cut in retakeCuts {
            guard let b = bounds(cut) else { continue }
            var (lo, hi) = b
            let snapshot = removed
            (lo, hi) = Self.trimToRepeated(lo: lo, hi: hi, words: sources[cut.source].words, fillers: options.fillerWords) {
                !snapshot.contains(WordRef(source: cut.source, index: $0))
            }
            guard lo <= hi else { continue }
            for i in lo...hi { removed.insert(WordRef(source: cut.source, index: i)) }
            retakes += 1
        }
        let kept = sources.enumerated().map { s, source in
            source.words.enumerated()
                .filter { !removed.contains(WordRef(source: s, index: $0.offset)) }
                .map(\.element)
                .sorted { $0.start < $1.start }
        }
        var (edl, report) = assemble(sources: sources, kept: kept, retakes: retakes, fillers: fillers, rambling: rambling, heardCuts: heard)
        report.summary = plan.summary.isEmpty ? nil : plan.summary
        return (edl, report)
    }

    /// A retake is an earlier try of something said again, so words at the edges of a retake cut that
    /// are never said again are real content: keep them. Only the edges are trimmed, so a take that
    /// was re-worded in the middle is still removed.
    /// `survives`: whether a later word stays in the edit; only surviving words count as the better take.
    static func trimToRepeated(lo: Int, hi: Int, words: [Word], fillers: Set<String>,
                               survives: (Int) -> Bool = { _ in true }) -> (Int, Int) {
        let ahead = (min(words.count, hi + 1)..<min(words.count, hi + 1 + 60)).filter(survives).map { words[$0].normalized }
        func repeated(_ i: Int) -> Bool {
            let t = words[i].normalized
            // Fragments ("f…"), fillers and tiny words don't count as content.
            if t.count <= 2 || fillers.contains(t) { return true }
            return ahead.contains { same(t, $0) }
        }
        var lo = lo, hi = hi
        while hi >= lo, !repeated(hi) { hi -= 1 }
        while lo <= hi, !repeated(lo) { lo += 1 }
        // Most of what's left must be said again, or this isn't an earlier take of anything that stays.
        let content = lo <= hi ? (lo...hi).filter { words[$0].normalized.count > 2 && !fillers.contains(words[$0].normalized) } : []
        let again = content.filter { i in ahead.contains { same(words[i].normalized, $0) } }.count
        if !content.isEmpty, again * 2 < content.count { return (lo, lo - 1) }
        return (lo, hi)
    }

    /// Most of a word's timing falls inside the span.
    static func inside(_ w: Word, _ span: ClosedRange<Double>) -> Bool {
        let overlap = min(w.end, span.upperBound) - max(w.start, span.lowerBound)
        return overlap > 0 && overlap >= 0.5 * max(0.01, w.end - w.start)
    }

    /// Builds clips around the kept words of each source.
    func assemble(sources: [SourceAnalysis], kept: [[Word]], retakes: Int, fillers: Int, rambling: Int?,
                  heardCuts: [[ClosedRange<Double>]] = []) -> (EditDecisionList, CutReport) {
        let footage = sources.reduce(0) { $0 + $1.duration }
        var clips: [Clip] = []
        for (i, source) in sources.enumerated() {
            let words = kept[i]
            if words.isEmpty {
                if source.words.isEmpty, let motion = source.motion, !motion.values.isEmpty {
                    // Silent footage (screen recordings, demos): shorten the frozen stretches.
                    clips += StillTrimmer.keepRanges(motion, hold: stillHold).map {
                        Clip(sourceIndex: i, start: $0.lowerBound, end: min(source.duration, $0.upperBound))
                    }
                } else if source.words.isEmpty, let loudness = source.loudness {
                    // No speech recognized: fall back to loudness so non-verbal clips aren't lost.
                    clips += loudRanges(loudness, duration: source.duration).map {
                        Clip(sourceIndex: i, start: $0.lowerBound, end: $0.upperBound)
                    }
                }
                continue
            }
            let keptStarts = Set(words.map(\.start))
            let removed = source.words.filter { !keptStarts.contains($0.start) }
            clips += speechRanges(words, removed: removed, source: source).map {
                Clip(sourceIndex: i, start: $0.lowerBound, end: $0.upperBound)
            }
        }
        // False starts found by sound may hold no recognized words; take their audio out too.
        clips = clips.flatMap { clip in
            var pieces = [clip]
            for cut in heardCuts.indices.contains(clip.sourceIndex) ? heardCuts[clip.sourceIndex] : [] {
                pieces = pieces.flatMap { p -> [Clip] in
                    guard cut.lowerBound < p.end, cut.upperBound > p.start else { return [p] }
                    var out: [Clip] = []
                    if cut.lowerBound > p.start { out.append(Clip(sourceIndex: p.sourceIndex, start: p.start, end: cut.lowerBound)) }
                    if cut.upperBound < p.end { out.append(Clip(sourceIndex: p.sourceIndex, start: cut.upperBound, end: p.end)) }
                    return out
                }
            }
            return pieces
        }
        clips = clips.filter { $0.duration >= options.minClip }
        // Viral edits open on the first word (the hook), so the very first clip gets no lead-in.
        if var first = clips.first, let firstWord = kept.indices.contains(first.sourceIndex) ? kept[first.sourceIndex].first : nil,
           firstWord.start >= first.start, firstWord.start - first.start > options.hookLeadIn {
            first.start = max(0, firstWord.start - options.hookLeadIn)
            clips[0] = first
        }

        let edl = EditDecisionList(clips: clips)
        let trims = countTrims(clips: clips, sources: sources)
        let report = CutReport(
            footageDuration: footage,
            finalDuration: edl.duration,
            trimCount: trims,
            retakesRemoved: retakes,
            fillersRemoved: fillers,
            estimatedTimeSaved: Self.estimateManualEditTime(footage: footage, trims: trims),
            ramblingRemoved: rambling
        )
        return (edl, report)
    }

    /// How long a frozen screen stays in silent footage: follows "Longest pause kept"
    /// (Tight about half a second, default about one, Relaxed about one and a half).
    var stillHold: Double { max(0.5, options.maxPause * 1.5) }

    /// A person scrubs the footage about twice and spends ~20 s finding and making each cut.
    public static func estimateManualEditTime(footage: Double, trims: Int) -> Double {
        footage * 2 + Double(trims) * 20
    }

    // MARK: - Phrases

    func groupPhrases(_ words: [TaggedWord]) -> [Phrase] {
        var phrases: [Phrase] = []
        var current: [TaggedWord] = []
        for w in words {
            if let last = current.last {
                let gap = w.word.start - last.word.end
                let endsSentence = last.word.text.last.map { ".!?".contains($0) } ?? false
                if w.source != last.source || gap > options.phraseGap || endsSentence {
                    phrases.append(Phrase(words: current))
                    current = []
                }
            }
            current.append(w)
        }
        if !current.isEmpty { phrases.append(Phrase(words: current)) }
        return phrases
    }

    func removeRetakes(from input: [Phrase]) -> ([Phrase], Int) {
        var removed = 0
        // Restarts inside a phrase: "so today I'm so today I'm going to show you".
        var phrases = input.map { phrase -> Phrase in
            let (p, n) = removeInPhraseRestarts(phrase)
            removed += n
            return p
        }

        // A phrase followed shortly by another take of the same line is a failed take.
        var keep = Array(repeating: true, count: phrases.count)
        for i in phrases.indices {
            let a = phrases[i].tokens
            guard !a.isEmpty else { keep[i] = false; continue }
            let upper = min(phrases.count, i + 1 + options.retakeLookahead)
            for j in (i + 1)..<max(i + 1, upper) where keep[j] {
                // A redo often runs on into the next line ("now we're after that." / "That time came…"),
                // so compare with the following lines joined together.
                let stream = (j..<min(phrases.count, j + 3)).filter { keep[$0] }.flatMap { phrases[$0].tokens }
                if isRetake(a, of: stream) {
                    keep[i] = false
                    removed += 1
                    break
                }
            }
        }
        phrases = zip(phrases, keep).filter(\.1).map(\.0)

        // A line that ends with an abandoned take of the next line:
        // "…you don't feel hungry, but I've been trying to get her to eat." / "But I've been trying to get her to eat, making…"
        // Trim the end of the earlier line from where the redo starts.
        for i in phrases.indices.dropLast() {
            let tokens = phrases[i].words.map(\.word.normalized)
            let next = phrases[i + 1].tokens
            guard tokens.count >= 6, next.count >= 3 else { continue }
            let earliest = max(1, tokens.count - 12)
            for p in earliest...(tokens.count - 3) where Self.same(tokens[p], next[0]) {
                let tail = tokens[p...].filter { !$0.isEmpty }
                let lcs = Self.lcsLength(Array(tail), Array(next.prefix(tail.count + 2)))
                if tail.count >= 3, Double(lcs) / Double(tail.count) >= 0.8 {
                    phrases[i].words.removeSubrange(p...)
                    removed += 1
                    break
                }
            }
        }
        phrases = phrases.filter { !$0.words.isEmpty }
        return (phrases, removed)
    }

    /// True when `earlier` looks like an attempt at the same line as `later`.
    func isRetake(_ earlier: [String], of later: [String]) -> Bool {
        guard !earlier.isEmpty, !later.isEmpty else { return false }
        // Compare the opening of each take; an abandoned take is usually a prefix of the good one.
        let n = min(8, max(earlier.count, 2))
        let a = Array(earlier.prefix(n))
        let b = Array(later.prefix(n + 2))
        // A lone word is only a false start when the next take opens with (a longer form of) it: "rock." / "G-rockin'…".
        if a.count == 1 {
            return earlier.count == 1 && b.prefix(2).contains { Self.same(a[0], $0) }
        }
        let lcs = Self.lcsLength(a, b)
        let ratio = Double(lcs) / Double(a.count)
        // The openings must line up, otherwise two lines that merely share words would collide.
        // Allow one dropped word at the start, which recognizers often lose on one take.
        let aligned = Self.same(a[0], b[0])
            || (a.count > 2 && Self.same(a[1], b[0]))
            || (b.count > 2 && Self.same(b[1], a[0]))
        return ratio >= options.retakeSimilarity && aligned
    }

    func removeInPhraseRestarts(_ phrase: Phrase) -> (Phrase, Int) {
        var words = phrase.words
        var removed = 0
        var changed = true
        while changed {
            changed = false
            let tokens = words.map(\.word.normalized)
            search: for n in stride(from: 5, through: 3, by: -1) where tokens.count >= n * 2 {
                for a in 0...(tokens.count - n * 2) {
                    let window = Array(tokens[a..<(a + n)])
                    let maxB = min(tokens.count - n, a + n + 6)
                    guard a + n <= maxB else { continue }
                    for b in (a + n)...maxB where Array(tokens[b..<(b + n)]) == window {
                        // A restart re-says the same thing: whatever came between the two copies must be
                        // what follows the second copy. "part of the exchange, part of the smiles" and
                        // "I was offered cake as I was offered food" are deliberate, so they stay.
                        let between = tokens[(a + n)..<b].filter { !$0.isEmpty }  // a dash isn't a word
                        let after = Array(tokens[(b + n)..<min(tokens.count, b + n + between.count)])
                        guard between.isEmpty || between == after else { continue }
                        words.removeSubrange(a..<b)
                        removed += 1
                        changed = true
                        break search
                    }
                }
            }
        }
        return (Phrase(words: words), removed)
    }

    /// Same word, allowing a cut-off or extended form ("rock" / "rockin'"). Four shared letters
    /// minimum, so "can" / "can't" and "the" / "they" stay different.
    static func same(_ x: String, _ y: String) -> Bool {
        if x == y { return true }
        guard x.count >= 4, y.count >= 4 else { return false }
        return zip(x, y).prefix { $0 == $1 }.count >= 4
    }

    static func lcsLength(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = Array(repeating: 0, count: b.count + 1)
        for x in a {
            var cur = Array(repeating: 0, count: b.count + 1)
            for (j, y) in b.enumerated() {
                cur[j + 1] = Self.same(x, y) ? prev[j] + 1 : max(prev[j + 1], cur[j])
            }
            prev = cur
        }
        return prev[b.count]
    }

    // MARK: - Ranges

    /// Keep ranges around `words`. Ranges never reach into, or bridge across, a removed word.
    func speechRanges(_ words: [Word], removed: [Word], source: SourceAnalysis) -> [ClosedRange<Double>] {
        var ranges: [ClosedRange<Double>] = []
        var lastWordEnd = -Double.infinity
        let threshold = options.silenceThreshold
        let voicedLevel = source.loudness.map(Self.voicedLevel)
        for original in words {
            // Recognizers often stretch a word over the pause next to it ("plus…" running into the
            // silence before "about"). Trim silence at the word's edges only: the middle is never
            // touched, so voiced sound can't be cut.
            var w = original
            if let loud = source.loudness, let level = voicedLevel, let (vs, ve) = Self.voicedEdges(of: w, in: loud, level: level) {
                if vs - w.start >= options.silentEdge { w.start = vs }
                if w.end - ve >= options.silentEdge { w.end = ve }
            }
            var start = w.start - options.padding
            var end = w.end + options.padding
            // Recognizers often stretch word boundaries into silence; tighten padding with audio.
            if let loud = source.loudness {
                let keepBefore = min(options.padding, options.breath), keepAfter = min(options.padding, options.breath)
                while start + 0.01 < w.start - keepBefore, loud.isSilent(at: start, threshold: threshold) { start += 0.01 }
                while end - 0.01 > w.end + keepAfter, loud.isSilent(at: end, threshold: threshold) { end -= 0.01 }
            }
            if let prev = removed.last(where: { $0.end <= w.start + 0.001 }) { start = max(start, prev.end) }
            if let next = removed.first(where: { $0.start >= w.end - 0.001 }) { end = min(end, next.start) }
            start = max(0, start)
            end = min(source.duration, end)
            guard end > start else { continue }

            let bridgesRemoved = removed.contains { $0.end > lastWordEnd && $0.start < w.start }
            if let last = ranges.last, start - last.upperBound <= options.maxPause, !bridgesRemoved {
                ranges[ranges.count - 1] = last.lowerBound...max(last.upperBound, end)
            } else {
                ranges.append(start...end)
            }
            lastWordEnd = w.end
        }
        return ranges
    }

    /// Level that counts as voiced for this recording: well above its background noise.
    static func voicedLevel(_ loud: Loudness) -> Float {
        guard !loud.decibels.isEmpty else { return -38 }
        let floor = loud.decibels.sorted()[loud.decibels.count / 10]
        return max(floor + 12, -50)
    }

    /// First and last voiced moment inside a word's timing, if any.
    static func voicedEdges(of w: Word, in loud: Loudness, level: Float) -> (Double, Double)? {
        let fd = loud.frameDuration
        guard fd > 0 else { return nil }
        let lo = max(0, Int(w.start / fd)), hi = min(loud.decibels.count, Int((w.end / fd).rounded(.up)))
        guard lo < hi, let first = (lo..<hi).first(where: { loud.decibels[$0] >= level }),
              let last = (lo..<hi).last(where: { loud.decibels[$0] >= level }) else { return nil }
        return (Double(first) * fd, Double(last + 1) * fd)
    }

    func loudRanges(_ loudness: Loudness, duration: Double) -> [ClosedRange<Double>] {
        var ranges: [ClosedRange<Double>] = []
        var runStart: Double?
        for (i, db) in loudness.decibels.enumerated() {
            let t = Double(i) * loudness.frameDuration
            if db >= options.silenceThreshold {
                if runStart == nil { runStart = t }
            } else if let s = runStart {
                ranges.append(s...t)
                runStart = nil
            }
        }
        if let s = runStart { ranges.append(s...loudness.duration) }

        var merged: [ClosedRange<Double>] = []
        for r in ranges {
            let padded = max(0, r.lowerBound - options.padding)...min(duration, r.upperBound + options.padding)
            if let last = merged.last, padded.lowerBound - last.upperBound <= options.maxPause {
                merged[merged.count - 1] = last.lowerBound...max(last.upperBound, padded.upperBound)
            } else {
                merged.append(padded)
            }
        }
        return merged
    }

    /// Number of places footage was removed (gaps between kept clips plus trimmed heads/tails).
    func countTrims(clips: [Clip], sources: [SourceAnalysis]) -> Int {
        var trims = 0
        for (i, source) in sources.enumerated() {
            let mine = clips.filter { $0.sourceIndex == i }
            guard let first = mine.first, let last = mine.last else {
                if source.duration > 0 { trims += 1 }
                continue
            }
            if first.start > 0.05 { trims += 1 }
            if source.duration - last.end > 0.05 { trims += 1 }
            trims += mine.count - 1
        }
        return trims
    }
}
