import Foundation
import AVFoundation
import QuartzCore
import CoreText
import EaseaCore

/// Turns a project's edit decisions into an AVComposition for preview and export.
enum VideoRenderer {
    struct Plan {
        var composition: AVMutableComposition
        var videoComposition: AVMutableVideoComposition
        var audioMix: AVMutableAudioMix
        var renderSize: CGSize
        /// The source files, retained for as long as the plan is played or exported.
        var sourceAssets: [AVURLAsset] = []
        /// Per source: maps upright source pixels to output pixels (before punch-in zooms).
        var placements: [CGAffineTransform] = []
        /// Per source: upright size in pixels.
        var uprightSizes: [CGSize] = []
        /// Output times where the punch-in zoom toggles, and the zoom itself.
        var zoomSwitches: [Double] = []
        var punch: CGAffineTransform = .identity
    }

    /// How far each clip's audio runs into the next when "overlap audio" is on.
    static let audioOverlap = 0.12

    static func makePlan(project: Project, sourceURLs: [URL]) async throws -> Plan {
        guard let edl = project.edl, !edl.clips.isEmpty else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "Nothing to render yet."])
        }

        struct Source {
            /// Kept alive on purpose: a track can't be read once its asset is deallocated
            /// (insertTimeRange then fails with -11800 / -12780).
            var asset: AVURLAsset
            var video: AVAssetTrack?
            var audio: AVAssetTrack?
            /// Where each track actually has media. Often shorter than the file, by a few frames.
            var videoRange: CMTimeRange = .invalid
            var audioRange: CMTimeRange = .invalid
            var transform: CGAffineTransform
            var size: CGSize
            var duration: Double
            var fps: Float
        }
        var sources: [Source] = []
        for url in sourceURLs {
            let asset = AVURLAsset(url: url)
            let video = try await asset.loadTracks(withMediaType: .video).first
            let audio = try await asset.loadTracks(withMediaType: .audio).first
            let duration = try await asset.load(.duration).seconds
            var transform = CGAffineTransform.identity
            var size = CGSize(width: 1080, height: 1920)
            var fps: Float = 30
            if let video {
                let (natural, preferred, rate) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
                transform = preferred
                size = natural
                fps = rate > 0 ? rate : 30
            }
            var source = Source(asset: asset, video: video, audio: audio, transform: transform, size: size, duration: duration, fps: fps)
            if let video { source.videoRange = try await video.load(.timeRange) }
            if let audio { source.audioRange = try await audio.load(.timeRange) }
            sources.append(source)
        }

        // Output size follows the first clip's (rotated) orientation, or the chosen frame shape.
        let first = sources[edl.clips[0].sourceIndex]
        let rotated = CGRect(origin: .zero, size: first.size).applying(first.transform)
        let natural = CGSize(width: abs(rotated.width).rounded(), height: abs(rotated.height).rounded())
        let settings = project.exportSettings
        let renderSize = outputSize(source: natural, shape: settings.shape)
        // Each source's own edge colour (and whether its edges are flat, like a screen recording),
        // used to fill any space the footage doesn't cover.
        var edges: [EdgeColor?] = []
        for src in sources { edges.append(await edgeColor(of: src.asset, at: src.duration / 2)) }
        let flat = edges.compactMap { $0 }.allSatisfy(\.flat) && edges.contains { $0 != nil }
        let fill = settings.fill ?? .auto
        let cropping = settings.shape != .original && (fill == .crop || (fill == .auto && !flat))
        let focus = CGPoint(x: settings.focusX ?? 0.5, y: settings.focusY ?? 0.4)

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        // Two audio tracks alternate so neighboring clips' audio can overlap and crossfade.
        let audioTracks = [
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
            composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
        ].compactMap { $0 }
        let mixParams = audioTracks.map { AVMutableAudioMixInputParameters(track: $0) }

        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: videoTrack)
        // Punch-in zooms on jump cuts and inside long shots, for the rhythm of viral UGC.
        let zoomSwitches = project.autoZoom != false ? AutoZoom.switchTimes(for: edl) : []
        let punch = punchIn(renderSize, scale: AutoZoom.scale)
        let overlap = project.overlapAudio ? audioOverlap : 0
        var cursor = CMTime.zero
        let timescale: CMTimeScale = 600

        for (i, clip) in edl.clips.enumerated() {
            let src = sources[clip.sourceIndex]
            let start = CMTime(seconds: clip.start, preferredTimescale: timescale)
            let duration = CMTime(seconds: clip.duration, preferredTimescale: timescale)

            if let video = src.video {
                try insert(CMTimeRange(start: start, duration: duration), of: video, available: src.videoRange,
                           into: videoTrack, at: cursor)
                let base = cropping
                    ? fillTransform(src.transform, natural: src.size, into: renderSize, focus: focus)
                    : fitTransform(src.transform, natural: src.size, into: renderSize)
                let outStart = cursor.seconds, outEnd = outStart + clip.duration
                func framing(at t: Double) -> CGAffineTransform {
                    AutoZoom.isZoomed(at: t, switches: zoomSwitches) ? base.concatenating(punch) : base
                }
                layer.setTransform(framing(at: outStart), at: cursor)
                for s in zoomSwitches where s > outStart + 0.01 && s < outEnd - 0.01 {
                    layer.setTransform(framing(at: s), at: CMTime(seconds: s, preferredTimescale: timescale))
                }
            } else {
                videoTrack.insertEmptyTimeRange(CMTimeRange(start: cursor, duration: duration))
            }

            if let audio = src.audio, !audioTracks.isEmpty {
                let t = i % audioTracks.count
                let isLast = i == edl.clips.count - 1
                let tail = isLast ? 0 : min(overlap, max(0, src.duration - clip.end))
                let range = CMTimeRange(start: start, duration: CMTime(seconds: clip.duration + tail, preferredTimescale: timescale))
                try insert(range, of: audio, available: src.audioRange, into: audioTracks[t], at: cursor,
                           padToFullLength: false)
                if tail > 0 {
                    let fade = CMTimeRange(start: cursor + duration, duration: CMTime(seconds: tail, preferredTimescale: timescale))
                    mixParams[t].setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: fade)
                    // Fade the next clip in under the tail.
                    let next = mixParams[(t + 1) % mixParams.count]
                    next.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: fade)
                }
            }
            cursor = cursor + duration
        }

        guard cursor > .zero else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "This video couldn't be loaded."])
        }
        // One instruction per clip, so space the footage doesn't cover takes that clip's own edge colour
        // (flat edges) or black (camera footage). Together they must cover the whole composition.
        var instructions: [AVMutableVideoCompositionInstruction] = []
        var t = CMTime.zero
        let total = max(cursor, composition.duration)
        for (i, clip) in edl.clips.enumerated() {
            let duration = CMTime(seconds: clip.duration, preferredTimescale: timescale)
            let end = i == edl.clips.count - 1 ? total : min(total, t + duration)
            guard end > t else { continue }
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = CMTimeRange(start: t, end: end)
            instruction.layerInstructions = [layer]
            if let edge = edges[clip.sourceIndex], edge.flat { instruction.backgroundColor = edge.color }
            instructions.append(instruction)
            t = end
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(first.fps.rounded()))
        videoComposition.instructions = instructions

        // Silent footage (screen recordings, B-roll) leaves the audio tracks empty, and an empty track
        // makes export fail ("operation not supported for this media"): remove them.
        var usedParams: [AVMutableAudioMixInputParameters] = []
        for (track, params) in zip(audioTracks, mixParams) {
            if track.segments.isEmpty { composition.removeTrack(track) } else { usedParams.append(params) }
        }
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = usedParams
        let uprights = sources.map { src -> CGSize in
            let r = CGRect(origin: .zero, size: src.size).applying(src.transform)
            return CGSize(width: abs(r.width), height: abs(r.height))
        }
        let placements = uprights.map { size in
            cropping ? fillPlacement(size, into: renderSize, focus: focus) : fitPlacement(size, into: renderSize)
        }
        return Plan(composition: composition, videoComposition: videoComposition, audioMix: audioMix,
                    renderSize: renderSize, sourceAssets: sources.map(\.asset), placements: placements,
                    uprightSizes: uprights, zoomSwitches: zoomSwitches, punch: punch)
    }

    /// Inserts `range` of a source track, clipped to where that track has media.
    /// Asking for time past a track's end throws, and phone videos often have a video track
    /// a few frames shorter than the file. With `padToFullLength`, any missing part is filled
    /// with an empty segment so following clips stay in sync.
    static func insert(_ range: CMTimeRange, of track: AVAssetTrack, available: CMTimeRange,
                       into target: AVMutableCompositionTrack, at time: CMTime, padToFullLength: Bool = true) throws {
        let usable = available.isValid ? range.intersection(available) : range
        let lead = usable.isEmpty ? range.duration : max(.zero, usable.start - range.start)
        if padToFullLength, lead > .zero {
            target.insertEmptyTimeRange(CMTimeRange(start: time, duration: lead))
        }
        if !usable.isEmpty, usable.duration > .zero {
            try target.insertTimeRange(usable, of: track, at: time + (padToFullLength ? lead : usable.start - range.start))
        }
        let filled = (padToFullLength ? lead : .zero) + (usable.isEmpty ? .zero : usable.duration)
        if padToFullLength, filled < range.duration {
            target.insertEmptyTimeRange(CMTimeRange(start: time + filled, duration: range.duration - filled))
        }
    }

    /// Scales the frame up around a point a little above centre, where faces usually are.
    static func punchIn(_ size: CGSize, scale: Double) -> CGAffineTransform {
        let cx = size.width / 2, cy = size.height * 0.42
        return CGAffineTransform(translationX: -cx, y: -cy)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: cx, y: cy))
    }

    struct EdgeColor { var color: CGColor; var flat: Bool }

    /// Median colour of a frame's outer border, and whether that border is one flat colour
    /// (screen recordings, slides, app demos) rather than camera footage.
    static func edgeColor(of asset: AVURLAsset, at time: Double) async -> EdgeColor? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        guard let image = try? await generator.image(at: CMTime(seconds: max(0, time), preferredTimescale: 600)).image else { return nil }
        let w = image.width, h = image.height
        guard w > 8, h > 8 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let band = max(2, min(w, h) / 25)
        var r: [Double] = [], g: [Double] = [], b: [Double] = []
        for y in 0..<h { for x in 0..<w where x < band || x >= w - band || y < band || y >= h - band {
            let i = (y * w + x) * 4
            r.append(Double(px[i])); g.append(Double(px[i + 1])); b.append(Double(px[i + 2]))
        } }
        func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        let (mr, mg, mb) = (median(r), median(g), median(b))
        let lum = zip(zip(r, g), b).map { 0.299 * $0.0 + 0.587 * $0.1 + 0.114 * $1 }
        let mean = lum.reduce(0, +) / Double(lum.count)
        let spread = (lum.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(lum.count)).squareRoot()
        return EdgeColor(color: CGColor(srgbRed: mr / 255, green: mg / 255, blue: mb / 255, alpha: 1), flat: spread < 8)
    }

    /// Output size for a frame shape: the footage's short side is kept, so no detail is thrown away
    /// by scaling down before the crop. Even dimensions, as video encoders require.
    static func outputSize(source: CGSize, shape: FrameShape) -> CGSize {
        guard let aspect = shape.aspect, source.width > 0, source.height > 0 else { return source }
        let short = min(source.width, source.height)
        func even(_ x: Double) -> Double { (x / 2).rounded() * 2 }
        return aspect >= 1
            ? CGSize(width: even(short * aspect), height: even(short))
            : CGSize(width: even(short), height: even(short / aspect))
    }

    /// Rotates a track upright and scales it to fill the render area, cropping what doesn't fit.
    /// `focus` places the crop: (0.5, 0.5) is centred, 0 shows the left/top edge, 1 the right/bottom.
    static func fillTransform(_ preferred: CGAffineTransform, natural: CGSize, into render: CGSize, focus: CGPoint) -> CGAffineTransform {
        let rect = CGRect(origin: .zero, size: natural).applying(preferred)
        let upright = preferred.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        return upright.concatenating(fillPlacement(CGSize(width: abs(rect.width), height: abs(rect.height)), into: render, focus: focus))
    }

    /// Upright source pixels → output pixels, filling the frame (cropping what doesn't fit).
    static func fillPlacement(_ upright: CGSize, into render: CGSize, focus: CGPoint) -> CGAffineTransform {
        let scale = max(render.width / upright.width, render.height / upright.height)
        let fx = min(1, max(0, focus.x)), fy = min(1, max(0, focus.y))
        let tx = (render.width - upright.width * scale) * fx
        let ty = (render.height - upright.height * scale) * fy
        return CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: tx, y: ty))
    }

    /// Upright source pixels → output pixels, fitting inside the frame.
    static func fitPlacement(_ upright: CGSize, into render: CGSize) -> CGAffineTransform {
        let scale = min(render.width / upright.width, render.height / upright.height)
        let tx = (render.width - upright.width * scale) / 2
        let ty = (render.height - upright.height * scale) / 2
        return CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: tx, y: ty))
    }

    /// Rotates a track upright and fits it inside the render area.
    static func fitTransform(_ preferred: CGAffineTransform, natural: CGSize, into render: CGSize) -> CGAffineTransform {
        let rect = CGRect(origin: .zero, size: natural).applying(preferred)
        let upright = preferred.concatenating(CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        let scale = min(render.width / rect.width, render.height / rect.height)
        let tx = (render.width - rect.width * scale) / 2
        let ty = (render.height - rect.height * scale) / 2
        return upright
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: tx, y: ty))
    }

    // MARK: - Burned-in text for export

    /// Adds captions and text overlays as Core Animation layers rendered into the video.
    static func addTextLayers(to plan: Plan, project: Project) {
        let size = plan.renderSize
        let parent = CALayer()
        parent.frame = CGRect(origin: .zero, size: size)
        parent.isGeometryFlipped = true // top-left origin, matching SwiftUI's preview
        let videoLayer = CALayer()
        videoLayer.frame = parent.frame
        parent.addSublayer(videoLayer)

        if project.captionsEnabled, let edl = project.edl {
            let style = project.captionStyle
            for item in CaptionBuilder.layout(project.captions, on: edl) {
                let text = style.uppercase ? item.text.uppercased() : item.text
                let layer = textLayer(text, font: style.font, size: style.size * size.width, color: style.textColor,
                                      background: style.background, center: CGPoint(x: 0.5, y: style.verticalPosition),
                                      in: size)
                show(layer, from: item.start, to: item.end)
                parent.addSublayer(layer)
            }
        }
        if TextSharpening.isEnabled, let analyses = project.analyses, let edl = project.edl {
            addSharpText(to: parent, plan: plan, analyses: analyses, edl: edl, includeCustom: TextSharpening.includesCustom)
        }
        for overlay in project.overlays {
            let layer = textLayer(overlay.text, font: overlay.font, size: overlay.size * size.width, color: overlay.color,
                                  background: overlay.background, center: CGPoint(x: overlay.x, y: overlay.y), in: size)
            show(layer, from: overlay.start, to: overlay.end)
            parent.addSublayer(layer)
        }

        plan.videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(
            postProcessingAsVideoLayer: videoLayer, in: parent)
    }

    /// Text burned into the footage, redrawn at full resolution: the original is hidden under its own
    /// background colour and the same words are drawn crisply in the same place, following reframing and
    /// punch-in zooms. Stylized text is left alone unless `includeCustom`.
    static func addSharpText(to parent: CALayer, plan: Plan, analyses: [SourceAnalysis], edl: EditDecisionList, includeCustom: Bool) {
        for (si, analysis) in analyses.enumerated() {
            guard let blocks = analysis.screenText, !blocks.isEmpty,
                  plan.placements.indices.contains(si), plan.uprightSizes.indices.contains(si) else { continue }
            let size = plan.uprightSizes[si], place = plan.placements[si]
            for item in ScreenTextTracker.layout(blocks.filter { includeCustom || !$0.custom }, sourceIndex: si, on: edl) {
                let b = item.block
                let base = CGRect(x: b.x * size.width, y: b.y * size.height, width: b.width * size.width, height: b.height * size.height)
                    .applying(place)
                // Split the visible span where the punch-in zoom toggles, one layer pair per framing.
                var edges = [item.start] + plan.zoomSwitches.filter { $0 > item.start + 0.01 && $0 < item.end - 0.01 } + [item.end]
                edges = Array(Set(edges)).sorted()
                for (a, z) in zip(edges, edges.dropFirst()) {
                    let zoomed = AutoZoom.isZoomed(at: (a + z) / 2, switches: plan.zoomSwitches)
                    let rect = zoomed ? base.applying(plan.punch) : base
                    guard rect.width.isFinite, rect.height.isFinite, rect.width > 2, rect.height > 2,
                          rect.intersects(CGRect(origin: .zero, size: plan.renderSize)) else { continue }
                    let layer = sharpTextLayer(b, in: rect)
                    show(layer, from: a, to: z)
                    parent.addSublayer(layer)
                }
            }
        }
    }

    private static func sharpTextLayer(_ b: ScreenTextBlock, in rect: CGRect) -> CALayer {
        func color(_ c: [Double], _ alpha: Double = 1) -> CGColor { CGColor(srgbRed: c[safe: 0], green: c[safe: 1], blue: c[safe: 2], alpha: alpha) }
        let pad = rect.height * 0.35
        let frame = rect.insetBy(dx: -pad, dy: -pad)
        let layer = CALayer()
        layer.frame = frame
        // Drawn into an image (always renders in export, unlike text layers), at 2x for crisp edges.
        let scale = 2.0
        let w = Int((frame.width * scale).rounded(.up)), h = Int((frame.height * scale).rounded(.up))
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                 space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return layer }
        ctx.scaleBy(x: scale, y: scale)
        // Cover the original text; the edge fades out so a slight colour shift never shows as a box.
        let steps = 8
        for i in 0..<steps {
            let inset = pad * Double(steps - i) / Double(steps)
            ctx.setFillColor(color(b.background, 1.0 / Double(steps - i)))
            ctx.fill(CGRect(origin: .zero, size: frame.size).insetBy(dx: inset * 0.9, dy: inset * 0.9))
        }
        ctx.setFillColor(color(b.background))
        ctx.fill(CGRect(origin: .zero, size: frame.size).insetBy(dx: pad * 0.6, dy: pad * 0.6))
        // The text: sized to the line, shrunk if it would run wider than the original.
        var size = rect.height * 0.78
        func line(_ s: Double) -> (CTLine, Double, CGFloat, CGFloat) {
            let font = CTFontCreateWithName((b.bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, s, nil)
            let text = NSAttributedString(string: b.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(b.ink),
            ])
            let l = CTLineCreateWithAttributedString(text)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CTLineGetTypographicBounds(l, &ascent, &descent, nil)
            return (l, width, ascent, descent)
        }
        var (ln, width, ascent, descent) = line(size)
        if width > rect.width * 1.04 { size *= rect.width * 1.04 / width; (ln, width, ascent, descent) = line(size) }
        let centered = abs((b.x + b.width / 2) - 0.5) < 0.04
        let x = centered ? (frame.width - width) / 2 : pad
        // Bitmap y runs up; centre the line's ink height in the box.
        let baseline = (frame.height - (ascent + descent)) / 2 + descent
        ctx.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(ln, ctx)
        layer.contents = ctx.makeImage()
        layer.contentsGravity = .resize
        return layer
    }

    /// A rounded background pill containing centered, wrapped text.
    private static func textLayer(_ text: String, font: FontChoice, size: Double, color: RGBA, background: RGBA?,
                                  center: CGPoint, in canvas: CGSize) -> CALayer {
        let ctFont = CTFontCreateWithName(font.rawValue as CFString, size, nil)
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter, CFRange(location: 0, length: 0), nil,
            CGSize(width: canvas.width * 0.86, height: .greatestFiniteMagnitude), nil)
        let textSize = CGSize(width: ceil(fit.width) + 2, height: ceil(fit.height))
        let padH = size * 0.35, padV = size * 0.15

        let container = CALayer()
        container.bounds = CGRect(x: 0, y: 0, width: textSize.width + padH * 2, height: textSize.height + padV * 2)
        container.position = CGPoint(x: center.x * canvas.width, y: center.y * canvas.height)
        container.backgroundColor = background?.cgColor
        container.cornerRadius = size * 0.25

        let label = CATextLayer()
        label.string = attributed
        label.isWrapped = true
        label.alignmentMode = .center
        label.contentsScale = 1
        label.frame = CGRect(origin: CGPoint(x: padH, y: padV), size: textSize)
        container.addSublayer(label)
        return container
    }

    /// Hidden by default, visible between `start` and `end` of the output timeline.
    private static func show(_ layer: CALayer, from start: Double, to end: Double) {
        layer.opacity = 0
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 1
        animation.toValue = 1
        animation.beginTime = start <= 0 ? AVCoreAnimationBeginTimeAtZero : start
        animation.duration = max(0.05, end - max(0, start))
        animation.isRemovedOnCompletion = false
        layer.add(animation, forKey: "visible")
    }
}

extension RGBA {
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

private extension Array where Element == Double {
    subscript(safe i: Int) -> Double { indices.contains(i) ? self[i] : 0 }
}

/// "Sharpen on-screen text" (You → Export quality). On by default; stylized text is left alone unless
/// the second switch is on.
enum TextSharpening {
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "sharpenText") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sharpenText") }
    }
    static var includesCustom: Bool {
        get { UserDefaults.standard.bool(forKey: "sharpenCustomText") }
        set { UserDefaults.standard.set(newValue, forKey: "sharpenCustomText") }
    }
}
