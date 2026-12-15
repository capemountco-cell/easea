import Foundation
import Photos
import AVFoundation
import Observation
import CoreGraphics
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A video in the person's Photos library.
struct LibraryVideo: Identifiable, Hashable {
    let id: String              // PHAsset.localIdentifier
    let date: Date
    let duration: Double
    let isFavorite: Bool
    /// Width over height as shown, so the library collage can size each tile to the video's own shape.
    var aspect: Double = 9.0 / 16.0
}

/// The Photos library's videos, newest first. The app shows these instead of recording its own.
@MainActor
@Observable
final class VideoLibrary: NSObject, PHPhotoLibraryChangeObserver {
    enum Access { case unknown, allowed, limited, denied }

    private(set) var access: Access = .unknown
    private(set) var videos: [LibraryVideo] = []
    @ObservationIgnored private var fetch: PHFetchResult<PHAsset>?
    @ObservationIgnored private let images = PHCachingImageManager()

    override init() {
        super.init()
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        access = Self.map(status)
        if access == .allowed || access == .limited { load() }
    }

    func requestAccess() async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        access = Self.map(status)
        if access == .allowed || access == .limited { load() }
    }

    private static func map(_ s: PHAuthorizationStatus) -> Access {
        switch s {
        case .authorized: .allowed
        case .limited: .limited
        case .denied, .restricted: .denied
        default: .unknown
        }
    }

    private func load() {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.video.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let result = PHAsset.fetchAssets(with: options)
        fetch = result
        var list: [LibraryVideo] = []
        list.reserveCapacity(result.count)
        result.enumerateObjects { asset, _, _ in
            list.append(LibraryVideo(id: asset.localIdentifier, date: asset.creationDate ?? .distantPast,
                                     duration: asset.duration, isFavorite: asset.isFavorite,
                                     aspect: asset.pixelHeight > 0 ? Double(asset.pixelWidth) / Double(asset.pixelHeight) : 9.0 / 16.0))
        }
        videos = list
        PHPhotoLibrary.shared().register(self)
    }

    nonisolated func photoLibraryDidChange(_ changeInstance: PHChange) {
        Task { @MainActor in
            guard let fetch, changeInstance.changeDetails(for: fetch) != nil else { return }
            self.load()
        }
    }

    private func asset(_ id: String) -> PHAsset? {
        PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
    }

    /// A thumbnail, roughly `side` pixels on its longer edge.
    func thumbnail(_ id: String, side: CGFloat = 480) async -> CGImage? {
        guard let asset = asset(id) else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat        // one callback only
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return await withCheckedContinuation { done in
            images.requestImage(for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: options) { image, _ in
                #if os(iOS)
                done.resume(returning: image?.cgImage)
                #else
                done.resume(returning: image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
                #endif
            }
        }
    }

    /// For the preview player.
    func playerItem(_ id: String) async -> AVPlayerItem? {
        guard let asset = asset(id) else { return nil }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .automatic
        return await withCheckedContinuation { done in
            PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in done.resume(returning: item) }
        }
    }

    /// Copies the video out of Photos into a temporary file the app owns (downloading it from iCloud if needed).
    func exportFile(_ id: String) async throws -> URL {
        guard let asset = asset(id) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "This video is no longer in your library."])
        }
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        options.version = .current
        options.deliveryMode = .highQualityFormat
        let avAsset: AVAsset = try await withCheckedThrowingContinuation { done in
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { av, _, info in
                if let av { done.resume(returning: av) }
                else {
                    let error = info?[PHImageErrorKey] as? Error
                    done.resume(throwing: error ?? CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "This video couldn't be opened."]))
                }
            }
        }
        let temp = FileManager.default.temporaryDirectory
        if let url = (avAsset as? AVURLAsset)?.url {
            let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
            let copy = temp.appendingPathComponent("\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: url, to: copy)
            return copy
        }
        // Edited or slow-motion videos come as compositions: render them to a file.
        let out = temp.appendingPathComponent("\(UUID().uuidString).mov")
        guard let session = AVAssetExportSession(asset: avAsset, presetName: AVAssetExportPresetHighestQuality) else {
            throw CocoaError(.fileWriteUnknown)
        }
        session.outputURL = out
        session.outputFileType = .mov
        await session.export()
        if let error = session.error { throw error }
        return out
    }
}
