import Foundation

/// How much the picture changes over time: for each sampled frame of a small grayscale copy, how many
/// pixels per 10,000 clearly changed since the previous one. Counting changed pixels (rather than
/// averaging the difference) keeps small actions, like a cursor or a highlight, from reading as frozen.
/// Measured only for videos without speech (screen recordings, app demos, B-roll).
public struct Motion: Codable, Hashable, Sendable {
    public var frameDuration: Double
    public var values: [Float]

    public init(frameDuration: Double, values: [Float]) {
        self.frameDuration = frameDuration
        self.values = values
    }

    public var duration: Double { Double(values.count) * frameDuration }

    /// Below this (about one pixel in 10,000) the frame is frozen.
    public static let stillLevel: Float = 1.0
}

/// Tightens silent footage by shortening stretches where nothing moves, the way the speech
/// editor shortens pauses. Moving parts are never cut.
public enum StillTrimmer {
    /// Stills shorter than this are part of the action, not a wait.
    static let minStill = 0.35

    /// Keep ranges. `hold`: how long a frozen stretch may stay (time to read what's on screen).
    /// The opening and closing stills (title and end cards) keep up to `cardHold`.
    public static func keepRanges(_ motion: Motion, hold: Double, cardHold: Double = 2.0) -> [ClosedRange<Double>] {
        let fd = motion.frameDuration
        let n = motion.values.count
        guard fd > 0, n > 0 else { return [] }
        var keep = [Bool](repeating: true, count: n)
        var i = 0
        while i < n {
            guard motion.values[i] < Motion.stillLevel else { i += 1; continue }
            var j = i
            while j < n, motion.values[j] < Motion.stillLevel { j += 1 }
            let length = Double(j - i) * fd
            if length >= minStill {
                let isCard = i == 0 || j == n
                let allowed = isCard ? max(hold, cardHold) : hold
                // A closing card keeps its end, so the video ends on it; anything else keeps its start.
                if j == n && i > 0 {
                    let drop = max(0, (j - i) - Int((allowed / fd).rounded()))
                    for k in i..<(i + drop) { keep[k] = false }
                } else {
                    for k in min(j, i + Int((allowed / fd).rounded()))..<j { keep[k] = false }
                }
            }
            i = j
        }
        var ranges: [ClosedRange<Double>] = []
        i = 0
        while i < n {
            guard keep[i] else { i += 1; continue }
            var j = i
            while j < n, keep[j] { j += 1 }
            ranges.append((Double(i) * fd)...(Double(j) * fd))
            i = j
        }
        // Very short moving bits would be dropped as too-short clips: pad them with the frozen
        // frames after them (which look identical), so no motion is lost.
        let end = Double(n) * fd
        for k in ranges.indices where ranges[k].upperBound - ranges[k].lowerBound < 0.25 {
            let limit = k + 1 < ranges.count ? ranges[k + 1].lowerBound : end
            ranges[k] = ranges[k].lowerBound...min(limit, ranges[k].lowerBound + 0.25)
        }
        return ranges
    }
}
