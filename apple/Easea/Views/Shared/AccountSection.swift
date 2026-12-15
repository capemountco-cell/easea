import SwiftUI

/// Sign in with an emailed code, and sync cuts across devices.
struct AccountSection: View {
    @Environment(CloudAccount.self) private var account
    @Environment(CloudSync.self) private var sync
    @State private var email = ""
    @State private var code = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Section {
            switch account.phase {
            case .signedOut:
                TextField("Email", text: $email)
                    #if os(iOS)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
                Button {
                    run { try await account.sendCode(to: email) }
                } label: {
                    Label("Email me a sign-in code", systemImage: "envelope")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(busy || !email.contains("@"))
            case .codeSent(let address):
                Text("Enter the code sent to \(address), or paste the sign-in link from that email (press and hold the link to copy it).")
                    .font(.footnote).foregroundStyle(.secondary)
                TextField("Code or link", text: $code)
                    #if os(iOS)
                    .textContentType(.oneTimeCode)
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                    .frame(minHeight: 44)
                Button {
                    run {
                        try await account.verify(code: code)
                        code = ""
                        sync.reset()
                        await sync.sync()
                    }
                } label: {
                    Text("Sign in").frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(busy || code.trimmingCharacters(in: .whitespaces).count < 6)
                Button("Use a different email") { code = ""; account.startOver() }
                    .frame(minHeight: 44)
            case .signedIn(let address):
                LabeledContent("Signed in as", value: address)
                Button {
                    Task { await sync.sync() }
                } label: {
                    HStack {
                        Label(syncTitle, systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if sync.state == .syncing { ProgressView() }
                    }
                    .frame(minHeight: 44)
                }
                .disabled(sync.state == .syncing)
                if case .failed(let message) = sync.state {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
                Button("Sign out", role: .destructive) {
                    account.signOut()
                    sync.reset()
                }
                .frame(minHeight: 44)
            }
            if busy { ProgressView().frame(maxWidth: .infinity) }
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("Account & sync")
        } footer: {
            Text("Sign in on your iPhone and Mac to see the same cuts on both. Your videos and edits are stored in your account so other devices can download them. Signing out keeps everything on this device.")
        }
    }

    private var syncTitle: String {
        if sync.state == .syncing { return sync.progressLabel.isEmpty ? "Syncing…" : sync.progressLabel }
        if let last = sync.lastSynced { return "Synced \(last.formatted(.relative(presentation: .named)))" }
        return "Sync now"
    }

    private func run(_ action: @escaping () async throws -> Void) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }
}
