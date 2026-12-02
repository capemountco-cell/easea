import XCTest
import AVFoundation
import CoreText
import ImageIO
import EaseaCore

/// On-screen text: Vision finds a caption burned into a video, and export redraws it.
final class ScreenTextRenderTests: XCTestCase {
    private var temp: [URL] = []
    override func tearDown() { temp.forEach { try? FileManager.default.removeItem(at: $0) } }

    /// 3 s, 720×900, light grey background with a bold dark caption, like an app promo.
    private func captionVideo(_ caption: String) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("caption-\(UUID().uuidString).mov")
        temp.append(url)
        let w = 720, h = 900, fps = 30
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(3 * fps) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
            let pb = try XCTUnwrap(buffer)
            CVPixelBufferLockBaseAddress(pb, [])
            let ctx = try XCTUnwrap(CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                              bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
            ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.945, blue: 0.94, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 44, nil)!
            let text = NSAttributedString(string: caption, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0.06, green: 0.07, blue: 0.07, alpha: 1)])
            let line = CTLineCreateWithAttributedString(text)
            let lw = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.textPosition = CGPoint(x: (Double(w) - lw) / 2, y: Double(h) - 140)   // near the top
            CTLineDraw(line, ctx)
            ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1))   // something moving below
            ctx.fill(CGRect(x: 100 + frame * 3, y: 300, width: 120, height: 120))
            CVPixelBufferUnlockBaseAddress(pb, [])
            adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    /// Saves a frame for inspection; CI uploads /tmp/render-test-frames when a test fails.
    static func save(_ image: CGImage, as name: String) {
        let dir = URL(fileURLWithPath: "/tmp/render-test-frames", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let dest = CGImageDestinationCreateWithURL(dir.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(dest, image, nil)
        CGImageDestinationFinalize(dest)
    }

    func testWholeVideoFillsWithItsOwnBackground() async throws {
        // A 4:5 screen-style video (flat light grey) exported 16:9: shown whole, sides in the same grey.
        let url = try await captionVideo("Keep only issues like this")
        var p = Project(title: "Fit")
        p.sources = [SourceMedia(fileName: "x.mov", duration: 3)]
        p.analyses = [SourceAnalysis(duration: 3, words: [])]
        p.edl = EditDecisionList(clips: [Clip(sourceIndex: 0, start: 0, end: 3)])
        p.exportSettings.apply(.youtube)                    // fill is auto: flat edges, so whole video
        TextSharpening.isEnabled = false
        let out = try await Exporter.export(project: p, sourceURLs: [url]) { _ in }
        temp.append(out)
        let frame = try await AVAssetImageGenerator(asset: AVURLAsset(url: out)).image(at: CMTime(seconds: 1, preferredTimescale: 600)).image
        Self.save(frame, as: "whole-video-fill.png")
        XCTAssertGreaterThan(frame.width, frame.height, "16:9")
        let w = frame.width, h = frame.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(frame, in: CGRect(x: 0, y: 0, width: w, height: h))
        for (x, y) in [(4, h / 2), (w - 5, h / 2), (4, 4)] {     // left and right fill, corner
            let i = (y * w + x) * 4
            let lum = 0.299 * Double(px[i]) + 0.587 * Double(px[i + 1]) + 0.114 * Double(px[i + 2])
            XCTAssertGreaterThan(lum, 200, "fill at (\(x),\(y)) is the video's light background, not black")
        }
        // And the caption is whole (not cropped off the sides).
        let found = try ScreenTextAnalyzer.recognize(frame, at: 1).map { $0.text.lowercased() }
        XCTAssertTrue(found.contains { $0.contains("issues like this") }, "\(found)")
    }

    func testFindsPlainCaption() async throws {
        let url = try await captionVideo("Mark one email as spam")
        let blocks = try await ScreenTextAnalyzer.blocks(in: url, duration: 3)
        let caption = try XCTUnwrap(blocks.first { $0.text.lowercased().contains("spam") }, "\(blocks.map(\.text))")
        XCTAssertFalse(caption.custom, "plain text on a flat background")
        XCTAssertEqual(caption.y, 140.0 / 900 - caption.height, accuracy: 0.05)
        XCTAssertLessThan(caption.ink.reduce(0, +), 0.6, "dark ink")
        XCTAssertGreaterThan(caption.background.reduce(0, +), 2.5, "light background")
        XCTAssertGreaterThanOrEqual(caption.end - caption.start, 2.0)
    }

    func testExportsWithSharpText() async throws {
        let url = try await captionVideo("Promos wait in Noise")
        var p = Project(title: "Sharp")
        p.sources = [SourceMedia(fileName: "x.mov", duration: 3)]
        var analysis = SourceAnalysis(duration: 3, words: [])
        do { analysis.screenText = try await ScreenTextAnalyzer.blocks(in: url, duration: 3) }
        catch { return XCTFail("stage 1, text analysis: \(error)") }
        XCTAssertFalse(analysis.screenText?.isEmpty ?? true)
        p.analyses = [analysis]
        p.edl = EditDecisionList(clips: [Clip(sourceIndex: 0, start: 0, end: 3)])
        p.exportSettings.apply(.tiktok)                     // reframed to 9:16: text must follow
        TextSharpening.isEnabled = true
        let out: URL
        do { out = try await Exporter.export(project: p, sourceURLs: [url]) { _ in } }
        catch { return XCTFail("stage 2, export: \(error)") }
        temp.append(out)
        let asset = AVURLAsset(url: out)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 3, accuracy: 0.2)
        // The caption is still readable in the export, at its new place.
        let gen = AVAssetImageGenerator(asset: asset)
        let frame: CGImage
        do { frame = try await gen.image(at: CMTime(seconds: 1.5, preferredTimescale: 600)).image }
        catch { return XCTFail("stage 3, frame grab: \(error)") }
        Self.save(frame, as: "sharp-text-export.png")
        let found = try ScreenTextAnalyzer.recognize(frame, at: 1.5).map { $0.text.lowercased() }
        XCTAssertTrue(found.contains { $0.contains("noise") }, "\(found)")
    }
}
