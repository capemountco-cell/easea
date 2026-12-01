import XCTest
import AVFoundation
import EaseaCore

/// Builds real video files on macOS and checks that edits play and export, including the
/// phone-video case where the video track ends before the file does.
final class VideoRendererTests: XCTestCase {
    private var tempFiles: [URL] = []

    override func tearDown() {
        for url in tempFiles { try? FileManager.default.removeItem(at: url) }
        super.tearDown()
    }

    /// Portrait clip like an iPhone's: landscape pixels plus a 90° rotation,
    /// with audio that runs `audioExtra` seconds past the last video frame.
    private func makeSourceVideo(videoSeconds: Double = 2.0, audioExtra: Double = 0.25) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("render-test-\(UUID().uuidString).mov")
        tempFiles.append(url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
        ])
        video.transform = CGAffineTransform(rotationAngle: .pi / 2)
        video.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
        ])
        audio.expectsMediaDataInRealTime = false
        writer.add(video)
        writer.add(audio)
        XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
        writer.startSession(atSourceTime: .zero)

        let fps = 30
        let frameCount = Int(videoSeconds * Double(fps))
        let sampleRate = 44_100
        let chunk = 4_410
        let audioChunks = Int(((videoSeconds + audioExtra) * Double(sampleRate)) / Double(chunk))

        var asbd = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0)
        var formatOut: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                       magicCookie: nil, extensions: nil, formatDescriptionOut: &formatOut)
        let format = try XCTUnwrap(formatOut)

        // Each input pulls its own data when the writer is ready, so neither can starve the other.
        async let videoDone: Void = withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var frame = 0
            video.requestMediaDataWhenReady(on: DispatchQueue(label: "test.video")) {
                while video.isReadyForMoreMediaData {
                    guard frame < frameCount, let pool = adaptor.pixelBufferPool else {
                        video.markAsFinished()
                        done.resume()
                        return
                    }
                    var buffer: CVPixelBuffer?
                    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                    guard let buffer else { continue }
                    CVPixelBufferLockBaseAddress(buffer, [])
                    memset(CVPixelBufferGetBaseAddress(buffer), Int32(frame * 4 % 255), CVPixelBufferGetDataSize(buffer))
                    CVPixelBufferUnlockBaseAddress(buffer, [])
                    adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
                    frame += 1
                }
            }
        }
        async let audioDone: Void = withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var index = 0
            audio.requestMediaDataWhenReady(on: DispatchQueue(label: "test.audio")) {
                while audio.isReadyForMoreMediaData {
                    guard index < audioChunks else {
                        audio.markAsFinished()
                        done.resume()
                        return
                    }
                    let bytes = chunk * 2
                    var block: CMBlockBuffer?
                    CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                       customBlockSource: nil, offsetToData: 0, dataLength: bytes,
                                                       flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
                    guard let block else { continue }
                    CMBlockBufferFillDataBytes(with: 0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes)
                    var sample: CMSampleBuffer?
                    CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                        allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: chunk,
                        presentationTimeStamp: CMTime(value: CMTimeValue(index * chunk), timescale: CMTimeScale(sampleRate)),
                        packetDescriptions: nil, sampleBufferOut: &sample)
                    if let sample { audio.append(sample) }
                    index += 1
                }
            }
        }
        _ = await (videoDone, audioDone)
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return url
    }

    private func project(clips: [Clip], sourceDuration: Double, overlap: Bool) -> Project {
        var p = Project(title: "Test")
        p.sources = [SourceMedia(fileName: "x.mov", duration: sourceDuration)]
        p.edl = EditDecisionList(clips: clips)
        p.overlapAudio = overlap
        p.captions = [Caption(sourceIndex: 0, start: 0.0, end: 0.5, text: "Hello there")]
        p.overlays = [TextOverlay(text: "Title", start: 0, end: 1)]
        return p
    }

    /// The clip runs to the end of the file, past the last video frame (the bug seen on device).
    private func phoneLikeClips(fileDuration: Double) -> [Clip] {
        [
            Clip(sourceIndex: 0, start: 1.0, end: fileDuration),
            Clip(sourceIndex: 0, start: 0.0, end: 0.5),
            Clip(sourceIndex: 0, start: 0.6, end: 0.9),
        ]
    }

    func testPlanForClipPastVideoTrackEnd() async throws {
        let url = try await makeSourceVideo()
        let fileDuration = try await AVURLAsset(url: url).load(.duration).seconds
        let clips = phoneLikeClips(fileDuration: fileDuration)
        let plan = try await VideoRenderer.makePlan(project: project(clips: clips, sourceDuration: fileDuration, overlap: false),
                                                    sourceURLs: [url])
        XCTAssertEqual(plan.renderSize, CGSize(width: 180, height: 320), "Portrait output")
        let expected = clips.reduce(0) { $0 + $1.duration }
        XCTAssertEqual(plan.composition.duration.seconds, expected, accuracy: 0.05)
    }

    @MainActor
    func testReframesToChosenShape() async throws {
        let url = try await makeSourceVideo()
        let fileDuration = try await AVURLAsset(url: url).load(.duration).seconds
        var p = project(clips: phoneLikeClips(fileDuration: fileDuration), sourceDuration: fileDuration, overlap: false)
        // Portrait 180×320 footage: short side 180 is kept.
        p.exportSettings.apply(.youtube)
        var plan = try await VideoRenderer.makePlan(project: p, sourceURLs: [url])
        XCTAssertEqual(plan.renderSize, CGSize(width: 320, height: 180), "16:9")
        p.exportSettings.frame = .square
        plan = try await VideoRenderer.makePlan(project: p, sourceURLs: [url])
        XCTAssertEqual(plan.renderSize, CGSize(width: 180, height: 180), "1:1")
        // Exports at the new shape with captions burned in.
        let out = try await Exporter.export(project: p, sourceURLs: [url]) { _ in }
        let track = try await AVURLAsset(url: out).loadTracks(withMediaType: .video).first
        let size = try await track?.load(.naturalSize)
        XCTAssertEqual(size.map { $0.width / $0.height } ?? 0, 1, accuracy: 0.02)
    }

    func testMeasuresMotion() async throws {
        // The test video changes brightness every frame: always moving.
        let url = try await makeSourceVideo()
        let measured = try await MotionAnalyzer.motion(of: url)
        let motion = try XCTUnwrap(measured)
        XCTAssertEqual(motion.frameDuration, 1.0 / 15, accuracy: 1e-6)
        XCTAssertEqual(motion.duration, 2.0, accuracy: 0.2)
        let moving = motion.values.dropFirst().filter { $0 >= Motion.stillLevel }.count
        XCTAssertGreaterThan(Double(moving) / Double(max(1, motion.values.count - 1)), 0.9)
    }

    func testFillTransformCoversFrame() {
        // Landscape 1920×1080 into vertical 1080×1920: height fills, sides are cropped.
        let render = CGSize(width: 1080, height: 1920)
        let t = VideoRenderer.fillTransform(.identity, natural: CGSize(width: 1920, height: 1080), into: render, focus: CGPoint(x: 0.5, y: 0.5))
        let r = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(t)
        XCTAssertEqual(r.height, 1920, accuracy: 0.5)
        XCTAssertLessThanOrEqual(r.minX, 0)
        XCTAssertGreaterThanOrEqual(r.maxX, 1080)
        XCTAssertEqual(r.midX, 540, accuracy: 0.5, "centred")
        let left = CGRect(x: 0, y: 0, width: 1920, height: 1080)
            .applying(VideoRenderer.fillTransform(.identity, natural: CGSize(width: 1920, height: 1080), into: render, focus: .zero))
        XCTAssertEqual(left.minX, 0, accuracy: 0.5, "focus 0 shows the left edge")
        XCTAssertEqual(VideoRenderer.outputSize(source: CGSize(width: 1920, height: 1080), shape: .vertical), CGSize(width: 1080, height: 1920))
        XCTAssertEqual(VideoRenderer.outputSize(source: CGSize(width: 1080, height: 1920), shape: .portrait), CGSize(width: 1080, height: 1350))
    }

    func testPreviewBecomesReadyToPlay() async throws {
        let url = try await makeSourceVideo()
        let fileDuration = try await AVURLAsset(url: url).load(.duration).seconds
        let plan = try await VideoRenderer.makePlan(
            project: project(clips: phoneLikeClips(fileDuration: fileDuration), sourceDuration: fileDuration, overlap: true),
            sourceURLs: [url])
        let item = AVPlayerItem(asset: plan.composition.copy() as! AVAsset)
        item.videoComposition = plan.videoComposition
        item.audioMix = plan.audioMix
        let player = AVPlayer(playerItem: item)
        for _ in 0..<100 where item.status == .unknown {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(item.status, .readyToPlay, "Player item failed: \(String(describing: item.error))")
        _ = player
    }

    func testExportWithCaptionsAndOverlap() async throws {
        let url = try await makeSourceVideo()
        let fileDuration = try await AVURLAsset(url: url).load(.duration).seconds
        let clips = phoneLikeClips(fileDuration: fileDuration)
        var p = project(clips: clips, sourceDuration: fileDuration, overlap: true)
        p.exportSettings = ExportSettings(resolution: .hd720, hevc: false)
        let output = try await Exporter.export(project: p, sourceURLs: [url]) { _ in }
        tempFiles.append(output)
        let exported = AVURLAsset(url: output)
        let duration = try await exported.load(.duration).seconds
        XCTAssertEqual(duration, clips.reduce(0) { $0 + $1.duration }, accuracy: 0.2)
        let videoTracks = try await exported.loadTracks(withMediaType: .video)
        XCTAssertEqual(videoTracks.count, 1)
    }
}
