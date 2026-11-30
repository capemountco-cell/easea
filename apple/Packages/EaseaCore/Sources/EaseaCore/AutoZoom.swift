import Foundation

/// Punch-in zooms that give a talking-head edit the visual rhythm of viral UGC.
///
/// Reference edits change the picture every 1.6–2.5 s (Benchmark/targets/ugc-speech.json).
/// Easea alternates between normal and punched-in framing at every jump cut (which also hides
/// the jump) and inside long shots, so no shot runs longer than `maxShot`.
public enum AutoZoom {
    public static let scale: Double = 1.12

    /// Output-timeline times where framing switches. Framing starts normal at 0 and flips at each time.
    public static func switchTimes(for edl: EditDecisionList, maxShot: Double = 2.4, minShot: Double = 0.9) -> [Double] {
        var times: [Double] = []
        var t = 0.0
        for (i, clip) in edl.clips.enumerated() {
            let d = clip.duration
            if i > 0 { times.append(t) }
            if d > maxShot {
                let pieces = Int((d / maxShot).rounded(.up))
                let step = d / Double(pieces)
                if step >= minShot {
                    for k in 1..<pieces { times.append(t + step * Double(k)) }
                }
            }
            t += d
        }
        // Drop switches too close together (very short clips) so the picture never flickers.
        var spaced: [Double] = []
        for time in times where time - (spaced.last ?? -.infinity) >= minShot * 0.5 {
            spaced.append(time)
        }
        return spaced
    }

    /// Whether the framing is punched in at `time`.
    public static func isZoomed(at time: Double, switches: [Double]) -> Bool {
        switches.filter { $0 <= time }.count % 2 == 1
    }
}
