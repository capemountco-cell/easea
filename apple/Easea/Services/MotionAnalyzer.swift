import Foundation
import AVFoundation
import CoreVideo
import EaseaCore

/// Measures how much the picture changes, for footage without speech (see StillTrimmer).
/// Reads a small grayscale copy at 15 frames a second, so it's fast even for long recordings.
enum MotionAnalyzer {
    static let sampleRate: Int32 = 15

    static func motion(of url: URL) async throws -> Motion? {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let upright = CGRect(origin: .zero, size: natural).applying(transform)
        let width: CGFloat = 160
        let height = max(2, (width * abs(upright.height) / max(1, abs(upright.width))).rounded())

        // A video composition scales (and rotates) each frame down before we read it.
        let composition = try await AVMutableVideoComposition.videoComposition(withPropertiesOf: asset)
        composition.renderSize = CGSize(width: width, height: height)
        composition.frameDuration = CMTime(value: 1, timescale: sampleRate)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
        ])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }

        var previous: [UInt8]?
        var values: [Float] = []
        // The reader hands over every frame whatever the composition's frame rate, so sample by
        // timestamp: one frame per 1/15 s, matching `frameDuration`.
        let step = 1 / Double(sampleRate)
        var nextTime = 0.0
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let time = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            if time.isFinite, time + step * 0.25 < nextTime { continue }
            nextTime += step
            guard let pixels = CMSampleBufferGetImageBuffer(buffer) else { continue }
            let luma = lumaPlane(pixels)
            if let previous, previous.count == luma.count, !luma.isEmpty {
                // Share of the picture that clearly changed. Counting changed pixels (not averaging
                // the difference) catches small actions: a cursor, a highlight, a menu opening.
                var changed = 0
                for k in luma.indices where abs(Int(luma[k]) - Int(previous[k])) > 6 { changed += 1 }
                values.append(Float(changed) * 10_000 / Float(luma.count))
            } else {
                values.append(previous == nil ? 0 : Motion.stillLevel * 10)
            }
            previous = luma
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
        return values.isEmpty ? nil : Motion(frameDuration: 1 / Double(sampleRate), values: values)
    }

    /// The Y (brightness) plane, row padding removed.
    private static func lumaPlane(_ pixels: CVPixelBuffer) -> [UInt8] {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return [] }
        let w = CVPixelBufferGetWidthOfPlane(pixels, 0), h = CVPixelBufferGetHeightOfPlane(pixels, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { out[y * w + x] = bytes[y * stride + x] } }
        return out
    }
}
