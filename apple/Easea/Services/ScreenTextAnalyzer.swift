import Foundation
import AVFoundation
import Vision
import CoreGraphics
import EaseaCore

/// Finds text that is part of the footage (captions, titles, labels), on device with Vision, once a
/// second. Feeds ScreenTextTracker, which decides what is plain enough to redraw sharply.
enum ScreenTextAnalyzer {
    static let step = 1.0

    static func blocks(in url: URL, duration: Double) async throws -> [ScreenTextBlock] {
        let asset = AVURLAsset(url: url)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true                    // upright, like the edit
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)

        var observations: [ScreenTextObservation] = []
        var t = 0.0
        while t < duration {
            try Task.checkCancellation()
            if let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image {
                observations += try recognize(image, at: t)
            }
            t += step
        }
        return ScreenTextTracker.track(observations, step: step)
    }

    static func recognize(_ image: CGImage, at time: Double) throws -> [ScreenTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image).perform([request])
        guard let results = request.results, !results.isEmpty, let pixels = Pixels(image) else { return [] }
        return results.compactMap { r in
            guard let top = r.topCandidates(1).first, !top.string.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            // Vision boxes are normalized with a bottom-left origin.
            let b = r.boundingBox
            let x = Double(b.minX), y = Double(1 - b.maxY), w = Double(b.width), h = Double(b.height)
            let style = pixels.style(x: x, y: y, w: w, h: h)
            return ScreenTextObservation(time: time, text: top.string, x: x, y: y, width: w, height: h,
                                         confidence: Double(top.confidence), backgroundNoise: style.noise,
                                         ink: style.ink, background: style.background, inkCoverage: style.coverage)
        }
    }

    /// RGBA pixels of a frame, for sampling text and background colours.
    struct Pixels {
        let width: Int, height: Int
        let data: [UInt8]

        init?(_ image: CGImage) {
            width = image.width; height = image.height
            var buf = [UInt8](repeating: 0, count: width * height * 4)
            guard let ctx = CGContext(data: &buf, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            data = buf
        }

        func rgb(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let i = (min(max(0, y), height - 1) * width + min(max(0, x), width - 1)) * 4
            return (Double(data[i]), Double(data[i + 1]), Double(data[i + 2]))
        }

        /// Background = the ring just outside the box; ink = the pixels inside that differ most from it.
        func style(x: Double, y: Double, w: Double, h: Double) -> (ink: [Double], background: [Double], noise: Double, coverage: Double) {
            let x0 = Int(x * Double(width)), y0 = Int(y * Double(height))
            let x1 = Int((x + w) * Double(width)), y1 = Int((y + h) * Double(height))
            let pad = max(3, (y1 - y0) / 3)
            var ring: [(Double, Double, Double)] = []
            for xx in stride(from: x0 - pad, through: x1 + pad, by: 2) { ring.append(rgb(xx, y0 - pad)); ring.append(rgb(xx, y1 + pad)) }
            for yy in stride(from: y0 - pad, through: y1 + pad, by: 2) { ring.append(rgb(x0 - pad, yy)); ring.append(rgb(x1 + pad, yy)) }
            let bg = (ring.map(\.0).sorted()[ring.count / 2], ring.map(\.1).sorted()[ring.count / 2], ring.map(\.2).sorted()[ring.count / 2])
            let lum = ring.map { 0.299 * $0.0 + 0.587 * $0.1 + 0.114 * $0.2 }
            let mean = lum.reduce(0, +) / Double(max(1, lum.count))
            let noise = (lum.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(max(1, lum.count))).squareRoot()
            var inkPixels: [(Double, Double, Double, Double)] = []
            var total = 0
            for yy in stride(from: y0, to: max(y0 + 1, y1), by: 1) {
                for xx in stride(from: x0, to: max(x0 + 1, x1), by: 1) {
                    let p = rgb(xx, yy); total += 1
                    let d = abs(p.0 - bg.0) + abs(p.1 - bg.1) + abs(p.2 - bg.2)
                    if d > 90 { inkPixels.append((p.0, p.1, p.2, d)) }
                }
            }
            let strongest = inkPixels.sorted { $0.3 > $1.3 }.prefix(max(1, inkPixels.count / 4))
            let n = Double(max(1, strongest.count))
            let ink = strongest.isEmpty ? [0, 0, 0]
                : [strongest.map(\.0).reduce(0, +) / n / 255, strongest.map(\.1).reduce(0, +) / n / 255, strongest.map(\.2).reduce(0, +) / n / 255]
            return (ink, [bg.0 / 255, bg.1 / 255, bg.2 / 255], noise, Double(inkPixels.count) / Double(max(1, total)))
        }
    }
}
