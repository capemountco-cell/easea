import Foundation
import Observation

/// Keeps projects (edit, captions, transcript) and their videos the same on every device signed in
/// to the same account. Last change wins, per project.
///
/// Backend: table `vidmate_projects` (id, user_id, title, document jsonb, media jsonb, deleted,
/// updated_at set by the server) and private storage bucket `vidmate-media`, path
/// `<user id>/<project id>/<file>`. Row-level security limits both to the owner.
@MainActor
@Observable
final class CloudSync {
    enum State: Equatable { case idle, syncing, failed(String) }

    private(set) var state: State = .idle
    private(set) var lastSynced: Date?
    private(set) var progressLabel = ""

    private let store: ProjectStore
    private let account: CloudAccount
    @ObservationIgnored private var meta: Meta
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false

    /// What this device has already sent and received.
    struct Meta: Codable {
        /// Project id → modifiedAt of the version the server has.
        var pushed: [UUID: Date] = [:]
        /// "projectID/fileName" already in storage.
        var uploaded: Set<String> = []
        /// Projects deleted here, with their files, still to delete on the server.
        var deletions: [UUID: [String]] = [:]
        /// Server time of the newest change pulled.
        var lastPull: String?
    }

    private var metaURL: URL { store.rootURL.deletingLastPathComponent().appendingPathComponent("sync.json") }

    init(store: ProjectStore, account: CloudAccount) {
        self.store = store
        self.account = account
        meta = Meta()
        if let data = try? Data(contentsOf: metaURL), let m = try? JSONDecoder().decode(Meta.self, from: data) { meta = m }
        store.onSaved = { [weak self] _ in self?.scheduleSync() }
        store.onDeleted = { [weak self] removed in self?.recordDeletions(removed) }
    }

    /// Coalesces bursts of edits into one sync a few seconds later.
    func scheduleSync(after seconds: Double = 4) {
        guard account.isSignedIn else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await self?.sync()
        }
    }

    func sync() async {
        guard account.isSignedIn, let client = account.client else { return }
        if running { again = true; return }
        running = true
        defer { running = false }
        repeat {
            again = false
            state = .syncing
            do {
                guard let token = try await account.accessToken(), let userID = account.session?.userID else { state = .idle; return }
                try await pushDeletions(client, token, userID)
                try await push(client, token, userID)
                try await pull(client, token, userID)
                lastSynced = .now
                state = .idle
            } catch {
                state = .failed(error.localizedDescription)
            }
            progressLabel = ""
            saveMeta()
        } while again
    }

    /// Forget this device's sync history (after signing out, or switching accounts).
    func reset() {
        meta = Meta()
        saveMeta()
        lastSynced = nil
        state = .idle
    }

    // MARK: - Steps

    private func recordDeletions(_ removed: [Project]) {
        guard account.isSignedIn else { return }
        for p in removed where meta.pushed[p.id] != nil {
            meta.deletions[p.id] = p.sources.map(\.fileName)
            meta.pushed[p.id] = nil
        }
        saveMeta()
        scheduleSync(after: 1)
    }

    private func pushDeletions(_ client: CloudClient, _ token: String, _ userID: String) async throws {
        for (id, files) in meta.deletions {
            let row: [String: Any] = ["id": id.uuidString, "title": "", "document": [String: Any](), "media": [String](), "deleted": true]
            try await client.send(client.request("rest/v1/vidmate_projects", method: "POST", token: token,
                                                 headers: ["Prefer": "resolution=merge-duplicates,return=minimal"], json: [row]))
            if !files.isEmpty {
                let paths = files.map { "\(userID)/\(id.uuidString)/\($0)" }
                try? await client.send(client.request("storage/v1/object/vidmate-media", method: "DELETE", token: token, json: ["prefixes": paths]))
            }
            meta.deletions[id] = nil
            meta.uploaded = meta.uploaded.filter { !$0.hasPrefix(id.uuidString) }
        }
    }

    private func push(_ client: CloudClient, _ token: String, _ userID: String) async throws {
        var skipped: [String] = []
        for project in store.projects where !project.status.isWorking {
            let modified = project.modifiedAt ?? project.createdAt
            if let sent = meta.pushed[project.id], sent >= modified { continue }
            do {
                try await push(project, modified: modified, client, token, userID)
            } catch let error as CloudError {
                // One project failing (e.g. a video over the storage plan's size limit) doesn't stop the rest.
                skipped.append("\(project.title): \(error.message)")
            }
        }
        if !skipped.isEmpty { throw CloudError(message: "Couldn't sync " + skipped.joined(separator: "; ")) }
    }

    private func push(_ project: Project, modified: Date, _ client: CloudClient, _ token: String, _ userID: String) async throws {
        let encoder = JSONEncoder()
        do {
            // Videos first, so another device never sees a project whose files aren't there yet.
            for (i, source) in project.sources.enumerated() {
                let key = "\(project.id.uuidString)/\(source.fileName)"
                guard !meta.uploaded.contains(key) else { continue }
                progressLabel = "Uploading \(project.title)" + (project.sources.count > 1 ? " (\(i + 1) of \(project.sources.count))" : "")
                var r = try client.request("storage/v1/object/vidmate-media/\(userID)/\(key)", method: "POST", token: token,
                                           headers: ["x-upsert": "true", "Content-Type": "video/quicktime"])
                r.timeoutInterval = 600
                let (data, response) = try await URLSession.shared.upload(for: r, fromFile: store.url(for: source, in: project))
                try client.check(response, data)
                meta.uploaded.insert(key)
                saveMeta()
            }
            var doc = project
            doc.progress = 0
            doc.progressLabel = ""
            let document = try JSONSerialization.jsonObject(with: encoder.encode(doc))
            let row: [String: Any] = ["id": project.id.uuidString, "title": project.title, "document": document,
                                      "media": project.sources.map(\.fileName), "deleted": false]
            try await client.send(client.request("rest/v1/vidmate_projects", method: "POST", token: token,
                                                 headers: ["Prefer": "resolution=merge-duplicates,return=minimal"], json: [row]))
            meta.pushed[project.id] = modified
        }
    }

    private func pull(_ client: CloudClient, _ token: String, _ userID: String) async throws {
        var query = [URLQueryItem(name: "select", value: "id,deleted,updated_at,document"),
                     URLQueryItem(name: "order", value: "updated_at.asc")]
        if let last = meta.lastPull { query.append(URLQueryItem(name: "updated_at", value: "gt.\(last)")) }
        let data = try await client.send(client.request("rest/v1/vidmate_projects", token: token, query: query))
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        let decoder = JSONDecoder()
        for row in rows {
            guard let idString = row["id"] as? String, let id = UUID(uuidString: idString) else { continue }
            // Marked as pulled only once handled, so a failed download is retried next time.
            let stamp = row["updated_at"] as? String
            if row["deleted"] as? Bool == true {
                if let local = store.project(id), (local.modifiedAt ?? local.createdAt) <= (meta.pushed[id] ?? .distantPast) {
                    store.delete([id], fromSync: true)
                }
                meta.pushed[id] = nil
                meta.lastPull = stamp ?? meta.lastPull
                continue
            }
            guard let docObject = row["document"],
                  let remote = try? decoder.decode(Project.self, from: JSONSerialization.data(withJSONObject: docObject)) else {
                meta.lastPull = stamp ?? meta.lastPull
                continue
            }
            let remoteModified = remote.modifiedAt ?? remote.createdAt
            if let local = store.project(id), (local.modifiedAt ?? local.createdAt) >= remoteModified {
                meta.lastPull = stamp ?? meta.lastPull
                continue
            }
            // Fetch any videos this device doesn't have yet, then show the project.
            for (i, source) in remote.sources.enumerated() where !store.hasFile(source, in: remote) {
                progressLabel = "Downloading \(remote.title)" + (remote.sources.count > 1 ? " (\(i + 1) of \(remote.sources.count))" : "")
                var r = try client.request("storage/v1/object/authenticated/vidmate-media/\(userID)/\(id.uuidString)/\(source.fileName)", token: token)
                r.timeoutInterval = 600
                let (file, response) = try await URLSession.shared.download(for: r)
                try client.check(response, nil)
                try store.placeFile(file, as: source, in: remote)
                meta.uploaded.insert("\(id.uuidString)/\(source.fileName)")
            }
            store.applyRemote(remote)
            meta.pushed[id] = remoteModified
            meta.lastPull = stamp ?? meta.lastPull
            saveMeta()
        }
    }

    private func saveMeta() {
        if let data = try? JSONEncoder().encode(meta) { try? data.write(to: metaURL, options: .atomic) }
    }
}
