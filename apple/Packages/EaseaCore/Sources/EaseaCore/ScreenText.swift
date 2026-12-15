import Foundation

/// Text that is part of the footage itself (captions, titles, labels burned into a screen recording or
/// a promo). Plain text on a flat background is redrawn at full resolution on export, so it stays sharp
/// when the video is cropped, reframed or zoomed. Stylized text (decorative fonts, animated text, text over
/// busy footage) is marked `custom` and left alone by default.
public struct ScreenTextBlock: Codable, Hashable, Sendable {
    public var text: String
    /// Normalized box in the upright source frame, top-left origin (0...1).
    public var x: Double, y: Double, width: Double, height: Double
    /// Source time range where the text is on screen.
    public var start: Double, end: Double
    /// sRGB 0...1.
    public var ink: [Double]
    public var background: [Double]
    public var bold: Bool
    /// Decorative, animated or over busy footage: not redrawn unless the user asks for it.
    public var custom: Bool

    public init(text: String, x: Double, y: Double, width: Double, height: Double, start: Double, end: Double,
                ink: [Double], background: [Double], bold: Bool, custom: Bool) {
        self.text = text; self.x = x; self.y = y; self.width = width; self.height = height
        self.start = start; self.end = end; self.ink = ink; self.background = background
        self.bold = bold; self.custom = custom
    }
}

/// One line of text found in one sampled frame.
public struct ScreenTextObservation: Sendable {
    public var time: Double
    public var text: String
    public var x: Double, y: Double, width: Double, height: Double
    /// Recognizer confidence 0...1. Decorative lettering reads poorly.
    public var confidence: Double
    /// How uniform the background around the text is (standard deviation, 0–255 scale).
    public var backgroundNoise: Double
    public var ink: [Double]
    public var background: [Double]
    /// Share of the box covered by ink (heavier strokes = bold).
    public var inkCoverage: Double

    public init(time: Double, text: String, x: Double, y: Double, width: Double, height: Double, confidence: Double,
                backgroundNoise: Double, ink: [Double], background: [Double], inkCoverage: Double) {
        self.time = time; self.text = text; self.x = x; self.y = y; self.width = width; self.height = height
        self.confidence = confidence; self.backgroundNoise = backgroundNoise; self.ink = ink
        self.background = background; self.inkCoverage = inkCoverage
    }
}

public enum ScreenTextTracker {
    /// Shorter than this on screen: a flicker or a transition, not readable text.
    static let minDuration = 0.6

    /// Groups per-frame observations into blocks: the same text in the same place across samples.
    /// `step`: time between samples.
    public static func track(_ observations: [ScreenTextObservation], step: Double) -> [ScreenTextBlock] {
        struct Open { var obs: [ScreenTextObservation] }
        var open: [Open] = []
        var done: [[ScreenTextObservation]] = []
        let byTime = Dictionary(grouping: observations, by: { Int(($0.time / step).rounded()) })
        guard let firstKey = byTime.keys.min(), let lastKey = byTime.keys.max() else { return [] }
        // Every sampled moment, including ones where no text was found (so blocks can close).
        for key in firstKey...(lastKey + 2) {
            let now = Double(key) * step
            let frame = byTime[key] ?? []
            var matched = Set<Int>()
            var stillOpen: [Open] = []
            for var o in open {
                guard let last = o.obs.last else { continue }
                if let i = frame.indices.first(where: { !matched.contains($0) && same(last, frame[$0]) }) {
                    matched.insert(i); o.obs.append(frame[i]); stillOpen.append(o)
                } else if now - last.time > step * 1.6 {
                    done.append(o.obs)                  // gone for more than one sample: closed
                } else {
                    stillOpen.append(o)                 // one missed sample is tolerated
                }
            }
            for (i, f) in frame.enumerated() where !matched.contains(i) { stillOpen.append(Open(obs: [f])) }
            open = stillOpen
        }
        done += open.map(\.obs)
        return done.compactMap { block(from: $0, step: step) }.sorted { $0.start < $1.start }
    }

    static func same(_ a: ScreenTextObservation, _ b: ScreenTextObservation) -> Bool {
        let ta = a.text.lowercased(), tb = b.text.lowercased()
        guard ta == tb || editDistance(ta, tb) <= max(1, min(ta.count, tb.count) / 8) else { return false }
        return iou(a, b) > 0.3          // allow movement so animated text is still one block (and marked custom)
    }

    static func block(from obs: [ScreenTextObservation], step: Double) -> ScreenTextBlock? {
        guard let first = obs.first, let last = obs.last else { return nil }
        let start = first.time, end = last.time + step
        guard end - start >= minDuration else { return nil }
        // The most common spelling (recognizers vary a letter here and there).
        let text = Dictionary(grouping: obs, by: \.text).max { $0.value.count < $1.value.count }?.key ?? first.text
        func median(_ xs: [Double]) -> Double { let s = xs.sorted(); return s[s.count / 2] }
        let cx = obs.map { $0.x + $0.width / 2 }, cy = obs.map { $0.y + $0.height / 2 }, hs = obs.map(\.height)
        let moved = (cx.max()! - cx.min()!) > 0.02 || (cy.max()! - cy.min()!) > 0.02
            || hs.max()! / max(1e-6, hs.min()!) > 1.12
        let confidence = obs.map(\.confidence).reduce(0, +) / Double(obs.count)
        let noise = median(obs.map(\.backgroundNoise))
        let custom = moved || confidence < 0.8 || noise > 10
        let mid = obs[obs.count / 2]
        return ScreenTextBlock(text: text, x: median(obs.map(\.x)), y: median(obs.map(\.y)),
                               width: median(obs.map(\.width)), height: median(obs.map(\.height)),
                               start: start, end: end, ink: mid.ink, background: mid.background,
                               bold: median(obs.map(\.inkCoverage)) > 0.2, custom: custom)
    }

    static func iou(_ a: ScreenTextObservation, _ b: ScreenTextObservation) -> Double {
        let ix = max(0, min(a.x + a.width, b.x + b.width) - max(a.x, b.x))
        let iy = max(0, min(a.y + a.height, b.y + b.height) - max(a.y, b.y))
        let inter = ix * iy
        return inter / max(1e-9, a.width * a.height + b.width * b.height - inter)
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    /// Places blocks on the output timeline (like captions): split around cuts, dropped where cut out.
    public static func layout(_ blocks: [ScreenTextBlock], sourceIndex: Int, on edl: EditDecisionList) -> [(block: ScreenTextBlock, start: Double, end: Double)] {
        var out: [(ScreenTextBlock, Double, Double)] = []
        for (clip, clipStart) in zip(edl.clips, edl.clipStartTimes) where clip.sourceIndex == sourceIndex {
            for b in blocks {
                let s = max(b.start, clip.start), e = min(b.end, clip.end)
                guard e - s > 0.05 else { continue }
                out.append((b, clipStart + s - clip.start, clipStart + e - clip.start))
            }
        }
        return out.map { (block: $0.0, start: $0.1, end: $0.2) }
    }
}
