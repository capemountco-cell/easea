import Foundation
import EaseaCore

/// A recorded or imported file belonging to a project. Files live in the project's folder.
struct SourceMedia: Codable, Hashable, Identifiable {
    var id = UUID()
    var fileName: String
    var duration: Double
}

enum CutStatus: Codable, Hashable {
    case draft
    case queued
    case processing
    case ready
    case failed(String)

    var isWorking: Bool { self == .queued || self == .processing }
}

/// sRGB color that can be saved to JSON and used by both SwiftUI and Core Animation.
struct RGBA: Codable, Hashable {
    var r: Double, g: Double, b: Double, a: Double = 1

    static let white = RGBA(r: 1, g: 1, b: 1)
    static let black = RGBA(r: 0, g: 0, b: 0)
    static let yellow = RGBA(r: 1, g: 0.86, b: 0.2)
    static let brand = RGBA(r: 0.29, g: 0.565, b: 0.886)
    static let presets: [RGBA] = [.white, .black, .yellow, .brand, RGBA(r: 1, g: 0.35, b: 0.4)]
}

/// Fonts that ship on both iOS and macOS, so exports look the same everywhere.
enum FontChoice: String, Codable, CaseIterable, Identifiable {
    case heavy = "AvenirNext-Heavy"
    case bold = "AvenirNext-Bold"
    case rounded = "ArialRoundedMTBold"
    case serif = "Georgia-Bold"
    case marker = "MarkerFelt-Wide"
    case mono = "Menlo-Bold"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .heavy: "Heavy"
        case .bold: "Bold"
        case .rounded: "Rounded"
        case .serif: "Serif"
        case .marker: "Marker"
        case .mono: "Mono"
        }
    }
}

struct CaptionStyle: Codable, Hashable {
    var font: FontChoice = .heavy
    /// Font size as a fraction of the video width, so it scales with resolution.
    var size: Double = 0.065
    var textColor: RGBA = .white
    var background: RGBA? = RGBA(r: 0, g: 0, b: 0, a: 0.55)
    /// Vertical center of the caption, 0 = top, 1 = bottom.
    var verticalPosition: Double = 0.72
    var uppercase = false
}

/// Free-form styled text placed on the video for a span of the output timeline.
struct TextOverlay: Codable, Hashable, Identifiable {
    var id = UUID()
    var text: String
    var font: FontChoice = .heavy
    var size: Double = 0.08
    var color: RGBA = .white
    var background: RGBA? = nil
    /// Normalized center position (0...1).
    var x: Double = 0.5
    var y: Double = 0.2
    var start: Double = 0
    var end: Double = 3
}

enum ExportResolution: String, Codable, CaseIterable, Identifiable {
    case hd720 = "720p", hd1080 = "1080p", uhd4K = "4K"
    var id: String { rawValue }
}

/// Shape of the finished video. Anything but `original` crops the footage to fill the frame.
enum FrameShape: String, Codable, CaseIterable, Identifiable {
    case original, vertical, portrait, square, landscape
    var id: String { rawValue }
    var label: String {
        switch self {
        case .original: "Original"
        case .vertical: "9:16"
        case .portrait: "4:5"
        case .square: "1:1"
        case .landscape: "16:9"
        }
    }
    /// Width ÷ height; nil keeps the footage's own shape.
    var aspect: Double? {
        switch self {
        case .original: nil
        case .vertical: 9.0 / 16
        case .portrait: 4.0 / 5
        case .square: 1
        case .landscape: 16.0 / 9
        }
    }
}

/// One-tap export settings for where the video will be posted.
enum ExportPlatform: String, Codable, CaseIterable, Identifiable {
    case tiktok, reels, shorts, youtube, x
    var id: String { rawValue }
    var label: String {
        switch self {
        case .tiktok: "TikTok"
        case .reels: "Reels"
        case .shorts: "Shorts"
        case .youtube: "YouTube"
        case .x: "X"
        }
    }
    var frame: FrameShape {
        switch self {
        case .tiktok, .reels, .shorts: .vertical
        case .youtube, .x: .landscape
        }
    }
    var resolution: ExportResolution { .hd1080 }
    /// H.264 everywhere: every platform accepts it, and it uploads without re-encoding surprises.
    var hevc: Bool { false }
    var summary: String { "\(frame.label) · \(resolution.rawValue) · H.264" }
}

/// How footage fills a frame of a different shape.
enum FillMode: String, Codable, CaseIterable, Identifiable {
    /// Whole video for screen recordings and graphics (flat-coloured edges), crop for camera footage.
    case auto
    case crop
    /// Never crop; leftover space takes the video's own edge colour.
    case whole
    var id: String { rawValue }
    var label: String {
        switch self {
        case .auto: "Auto"
        case .crop: "Crop"
        case .whole: "Whole video"
        }
    }
}

struct ExportSettings: Codable, Hashable {
    var resolution: ExportResolution = .hd1080
    var hevc = true
    /// nil = original shape.
    var frame: FrameShape?
    /// The platform these settings were picked for, until changed by hand.
    var platform: ExportPlatform?
    /// Where the crop sits when the footage doesn't match the frame (0 = left/top, 1 = right/bottom).
    var focusX: Double?
    var focusY: Double?
    /// nil = auto.
    var fill: FillMode?

    var shape: FrameShape { frame ?? .original }

    mutating func apply(_ p: ExportPlatform) {
        platform = p
        frame = p.frame
        resolution = p.resolution
        hevc = p.hevc
    }
}

struct Project: Codable, Hashable, Identifiable {
    var id = UUID()
    var title: String
    var createdAt = Date()
    var folder: String?
    var sources: [SourceMedia] = []
    /// The Photos library video this edit was made from.
    var photoAssetID: String?

    var status: CutStatus = .draft
    var progress: Double = 0
    var progressLabel: String = ""

    /// Transcript + loudness per source; kept so re-cutting with new settings is instant.
    var analyses: [SourceAnalysis]?
    var edl: EditDecisionList?
    var report: CutReport?
    /// The Claude editor's decisions, kept so re-cuts don't need another request.
    var aiPlan: CutPlan?
    /// Whether the "time saved" card has been shown for the current cut.
    var reportSeen = false

    var captions: [Caption] = []
    var captionsEnabled = true
    var captionStyle = CaptionStyle()
    var overlays: [TextOverlay] = []

    /// Punch-in zooms on cuts and long shots (nil = on).
    var autoZoom: Bool?
    /// Let each cut's audio bleed slightly into the next for smoother transitions.
    var overlapAudio = false
    var exportSettings = ExportSettings()

    /// Last local change; sync keeps the newest version of each project.
    var modifiedAt: Date?
    /// Anonymous quality tracking: a random id per automatic edit, and how much the user changed it.
    var qualityID: UUID?
    var userEdits: Int?
    var reEdits: Int?

    var footageDuration: Double { sources.reduce(0) { $0 + $1.duration } }
}
