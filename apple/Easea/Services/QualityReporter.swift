import Foundation
import EaseaCore

/// Anonymous numbers about each edit, so automatic editing can be tuned on real videos, not just
/// the test set. Never sends video, audio, words, titles or account details: only durations and
/// counts, tied to a random install id. Turn off in You → Help improve editing.
///
/// Backend: insert-only table `vidmate_edit_quality` (row-level security allows inserts, no reads).
enum QualityReporter {
    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "shareQuality") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "shareQuality") }
    }

    /// Random id for this install, not linked to the account.
    static var installID: String {
        if let id = UserDefaults.standard.string(forKey: "qualityInstallID") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "qualityInstallID")
        return id
    }

    /// kind: "cut" when an automatic edit finishes, "export" when the video is saved or shared.
    static func send(_ kind: String, project: Project, pace: String? = nil) {
        guard isEnabled, let client = CloudClient(), let edl = project.edl, let editID = project.qualityID else { return }
        let report = project.report
        let heard = project.analyses?.reduce(0) { $0 + ($1.heardRetakes?.count ?? 0) } ?? 0
        let words = project.analyses?.reduce(0) { $0 + $1.words.count } ?? 0
        #if os(iOS)
        let platform = "ios"
        #else
        let platform = "macos"
        #endif
        var row: [String: Any] = [
            "kind": kind,
            "install_id": installID,
            "edit_id": editID.uuidString,
            "app_version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "platform": platform,
            "editor": report?.editor ?? "",
            "footage_sec": round2(project.footageDuration),
            "final_sec": round2(edl.duration),
            "source_count": project.sources.count,
            "clip_count": edl.clips.count,
            "word_count": words,
            "retakes_removed": report?.retakesRemoved ?? 0,
            "fillers_removed": report?.fillersRemoved ?? 0,
            "heard_retakes": heard,
            "user_edits": project.userEdits ?? 0,
            "re_edits": project.reEdits ?? 0,
            "captions": project.captionsEnabled,
        ]
        if let pace { row["pace"] = pace }
        guard let request = try? client.request("rest/v1/vidmate_edit_quality", method: "POST",
                                                headers: ["Prefer": "return=minimal"], json: row) else { return }
        Task.detached { try? await client.send(request) }
    }

    private static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
}
