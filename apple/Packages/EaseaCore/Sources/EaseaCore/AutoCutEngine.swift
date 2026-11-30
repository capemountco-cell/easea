import Foundation

/// Tuning knobs for the automatic first cut.
public struct CutOptions: Codable, Hashable, Sendable {
    /// Audio quieter than this counts as silence.
    public var silenceThreshold: Float = -38
    /// Pauses longer than this get cut down.
    /// Viral UGC keeps pauses up to ~0.7 s (see Benchmark/targets); shorter ones stay whole.
    public var maxPause: Double = 0.55
    /// Breathing room kept before and after speech.
    public var padding: Double = 0.12
    /// Silence always kept either side of speech at a cut, so edits breathe instead of sounding clipped.
    public var breath: Double = 0.1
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
    /// Words longer than this are assumed to have been stretched over silence (see refineTimings).
    public var maxWordDuration: Double = 1.0
    /// Repair stretched word timings with the audio before editing.
    public var refineWordTimings = true
    public var fillerWords: Set<String> = ["um", "umm", "uh", "uhh", "uhm", "erm", "er", "ah", "hmm", "mm"]

    public init() {}
}

/// Turns transcripts and loudness into an edit: keeps the last good take of each line,
/// drops fillers, false starts and dead air.
public struct AutoCutEngine: Sendable {
    public var options: CutOptions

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

    /// Recognizers sometimes stretch one word over a pause and a false start before it
    /// ("really" lasting 2.7 s). Using the audio, shrink an over-long word to the last burst of
    /// speech inside it, which is where the word actually is.
    public func refineTimings(_ source: SourceAnalysis) -> SourceAnalysis {
        guard options.refineWordTimings, let loud = source.loudness, loud.frameDuration > 0 else { return source }
        var out = source
        let fd = loud.frameDuration
        for i in out.words.indices {
            let w = out.words[i]
            guard w.end - w.start > options.maxWordDuration else { continue }
            let lo = max(0, Int(w.start / fd)), hi = min(loud.decibels.count, Int(w.end / fd))
            guard lo < hi else { continue }
            // Walk back from the end: the last loud run is the word; stop at a real pause.
            var j = hi - 1
            while j > lo, loud.decibels[j] < options.silenceThreshold { j -= 1 }
            var quiet = 0, k = j
            while k > lo {
                if loud.decibels[k] < options.silenceThreshold {
                    quiet += 1
                    if Double(quiet) * fd >= 0.2 { break }
                } else { quiet = 0 }
                k -= 1
            }
            let newStart = Double(k + quiet) * fd
            if newStart > w.start + 0.15, w.end - newStart >= 0.08 {
                out.words[i].start = newStart
            }
        }
        return out
    }

    /// On-device editing with rules: retakes, restarts, fillers and pauses.
    public func makeCut(sources input: [SourceAnalysis]) -> (EditDecisionList, CutReport) {
        let sources = input.map(refineTimings)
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
        return assemble(sources: sources, kept: kept, retakes: retakes, fillers: fillers, rambling: nil)
    }

    /// Applies an edit decided elsewhere (the Claude editor): `plan` names the words to drop;
    /// this engine turns the remaining words into tight clips.
    public func makeCut(sources input: [SourceAnalysis], plan: CutPlan) -> (EditDecisionList, CutReport) {
        let sources = input.map(refineTimings)
        var removed = Set<WordRef>()
        var retakes = 0, fillers = 0, rambling = 0
        for cut in plan.cuts where sources.indices.contains(cut.source) {
            let count = sources[cut.source].words.count
            let lo = max(0, min(cut.firstWord, cut.lastWord)), hi = min(count - 1, max(cut.firstWord, cut.lastWord))
            guard lo <= hi else { continue }
            for i in lo...hi { removed.insert(WordRef(source: cut.source, index: i)) }
            switch cut.reason {
            case "filler": fillers += 1
            case "rambling", "off_script": rambling += 1
            default: retakes += 1
            }
        }
        let kept = sources.enumerated().map { s, source in
            source.words.enumerated()
                .filter { !removed.contains(WordRef(source: s, index: $0.offset)) }
                .map(\.element)
                .sorted { $0.start < $1.start }
        }
        var (edl, report) = assemble(sources: sources, kept: kept, retakes: retakes, fillers: fillers, rambling: rambling)
        report.summary = plan.summary.isEmpty ? nil : plan.summary
        return (edl, report)
    }

    /// Builds clips around the kept words of each source.
    func assemble(sources: [SourceAnalysis], kept: [[Word]], retakes: Int, fillers: Int, rambling: Int?) -> (EditDecisionList, CutReport) {
        let footage = sources.reduce(0) { $0 + $1.duration }
        var clips: [Clip] = []
        for (i, source) in sources.enumerated() {
            let words = kept[i]
            if words.isEmpty {
                // No speech recognized: fall back to loudness so non-verbal clips aren't lost.
                if source.words.isEmpty, let loudness = source.loudness {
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
        clips = clips.filter { $0.duration >= options.minClip }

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
        return (phrases, removed)
    }

    /// True when `earlier` looks like an attempt at the same line as `later`.
    func isRetake(_ earlier: [String], of later: [String]) -> Bool {
        guard !earlier.isEmpty, !later.isEmpty else { return false }
        // Compare the opening of each take; an abandoned take is usually a prefix of the good one.
        let n = min(8, max(earlier.count, 2))
        let a = Array(earlier.prefix(n))
        let b = Array(later.prefix(n + 2))
        guard a.count >= 2 || (a.count == 1 && b.first == a.first && earlier.count == 1) else { return false }
        let lcs = Self.lcsLength(a, b)
        let ratio = Double(lcs) / Double(a.count)
        // The openings must line up, otherwise two lines that merely share words would collide.
        // Allow one dropped word at the start, which recognizers often lose on one take.
        let aligned = a.first == b.first
            || (a.count > 2 && a[1] == b.first)
            || (b.count > 2 && b[1] == a.first)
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
                        let between = Array(tokens[(a + n)..<b])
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

    static func lcsLength(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = Array(repeating: 0, count: b.count + 1)
        for x in a {
            var cur = Array(repeating: 0, count: b.count + 1)
            for (j, y) in b.enumerated() {
                cur[j + 1] = x == y ? prev[j] + 1 : max(prev[j + 1], cur[j])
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
        for w in words {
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
