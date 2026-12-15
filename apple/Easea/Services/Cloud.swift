import Foundation
import Observation
import Security

/// The app's backend (Supabase: Postgres, auth and file storage behind one URL; see docs/cloud-setup.md).
/// Empty = not set up yet; account and sync stay hidden until it is.
enum CloudConfig {
    /// Supabase project URL.
    static let url = "https://qxicmbqqyedtggaowvrr.supabase.co"
    /// Publishable key. Safe to ship: row-level security decides what each user can touch.
    static let publishableKey = "sb_publishable_2DraoIRP7pOVEWa6syJeFQ_iA6qyw5M"

    static var isConfigured: Bool { !url.isEmpty && !publishableKey.isEmpty }
}

struct CloudError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// Minimal REST client for auth, the database and storage.
struct CloudClient: Sendable {
    var base: URL
    var key: String

    init?() {
        guard CloudConfig.isConfigured, let base = URL(string: CloudConfig.url) else { return nil }
        self.base = base
        self.key = CloudConfig.publishableKey
    }

    func request(_ path: String, method: String = "GET", token: String? = nil, query: [URLQueryItem] = [],
                 headers: [String: String] = [:], json: Any? = nil) throws -> URLRequest {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query
            // "+" (in timestamps) would be read as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        var r = URLRequest(url: components.url!)
        r.httpMethod = method
        r.setValue(key, forHTTPHeaderField: "apikey")
        r.setValue("Bearer \(token ?? key)", forHTTPHeaderField: "Authorization")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return r
    }

    @discardableResult
    func send(_ r: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: r)
        try check(response, data)
        return data
    }

    func check(_ response: URLResponse, _ data: Data?) throws {
        guard let http = response as? HTTPURLResponse else { throw CloudError(message: "No response from the server.") }
        if http.statusCode == 413 { throw CloudError(message: "this video is larger than the storage plan allows.") }
        guard (200..<300).contains(http.statusCode) else {
            let body = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let text = (body?["msg"] ?? body?["message"] ?? body?["error_description"] ?? body?["error"]) as? String
            throw CloudError(message: text ?? "Server error \(http.statusCode).")
        }
    }
}

/// Signed-in session, kept in the Keychain.
struct CloudSession: Codable, Sendable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userID: String
    var email: String
}

/// Account: sign in with a 6-digit code sent by email (no password).
@MainActor
@Observable
final class CloudAccount {
    enum Phase: Equatable { case signedOut, codeSent(email: String), signedIn(email: String) }

    private(set) var phase: Phase = .signedOut
    private(set) var session: CloudSession? {
        didSet { Keychain.save(session, key: "cloudSession") }
    }
    let client = CloudClient()

    var isAvailable: Bool { client != nil }
    var isSignedIn: Bool { session != nil }

    init() {
        session = Keychain.load(CloudSession.self, key: "cloudSession")
        if let s = session { phase = .signedIn(email: s.email) }
    }

    func sendCode(to email: String) async throws {
        guard let client else { return }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        try await client.send(client.request("auth/v1/otp", method: "POST", json: ["email": email, "create_user": true]))
        phase = .codeSent(email: email)
    }

    /// `code`: the 6-digit code from the email, or the sign-in link copied from it.
    func verify(code: String) async throws {
        guard let client, case .codeSent(let email) = phase else { return }
        let input = code.trimmingCharacters(in: .whitespacesAndNewlines)
        var body: [String: Any] = ["type": "email", "email": email, "token": input]
        if let link = URLComponents(string: input), let hash = link.queryItems?.first(where: { $0.name == "token" })?.value {
            // The link carries a hashed token instead of the code.
            body = ["type": link.queryItems?.first(where: { $0.name == "type" })?.value ?? "email", "token_hash": hash]
        }
        let data = try await client.send(client.request("auth/v1/verify", method: "POST", json: body))
        session = try Self.parseSession(data, email: email)
        phase = .signedIn(email: email)
    }

    func startOver() { phase = session.map { .signedIn(email: $0.email) } ?? .signedOut }

    func signOut() {
        if let client, let token = session?.accessToken,
           let r = try? client.request("auth/v1/logout", method: "POST", token: token) {
            Task { try? await client.send(r) }
        }
        session = nil
        phase = .signedOut
    }

    /// A valid access token, refreshing it when it's about to expire. nil = signed out.
    func accessToken() async throws -> String? {
        guard let client, var s = session else { return nil }
        if s.expiresAt.timeIntervalSinceNow > 60 { return s.accessToken }
        do {
            let data = try await client.send(client.request("auth/v1/token", method: "POST",
                                                            query: [URLQueryItem(name: "grant_type", value: "refresh_token")],
                                                            json: ["refresh_token": s.refreshToken]))
            s = try Self.parseSession(data, email: s.email)
            session = s
            return s.accessToken
        } catch let error as CloudError {
            // The refresh token was revoked or expired: sign in again.
            signOut()
            throw error
        }
    }

    private static func parseSession(_ data: Data, email: String) throws -> CloudSession {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String, let refresh = obj["refresh_token"] as? String,
              let user = obj["user"] as? [String: Any], let id = user["id"] as? String else {
            throw CloudError(message: "That code didn't work. Try again.")
        }
        let expiresIn = obj["expires_in"] as? Double ?? 3600
        return CloudSession(accessToken: access, refreshToken: refresh, expiresAt: Date().addingTimeInterval(expiresIn),
                            userID: id, email: (user["email"] as? String) ?? email)
    }
}

enum Keychain {
    static func save<T: Encodable>(_ value: T?, key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                    kSecAttrService as String: "com.easea.app"]
        SecItemDelete(query as CFDictionary)
        guard let value, let data = try? JSONEncoder().encode(value) else { return }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                    kSecAttrService as String: "com.easea.app", kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
