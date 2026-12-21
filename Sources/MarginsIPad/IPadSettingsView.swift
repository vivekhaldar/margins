import MarginsCore
import MarginsShared
import SwiftUI
import UserNotifications

struct IPadSettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var sync = SyncController.shared
    @Environment(\.dismiss) private var dismiss
    @State private var iosClientID = ""

    var body: some View {
        NavigationStack {
            List {
                NavigationLink("Providers") { IPadProvidersSettings(state: state) }
                NavigationLink("Appearance") { IPadAppearanceSettings(state: state) }
                NavigationLink("Notifications") { IPadNotificationsSettings() }
                syncSection
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { iosClientID = sync.oauthConfig.clientID }
        }
    }

    private var syncSection: some View {
        Section {
            LabeledContent("Status", value: statusDescription)
            if let last = sync.index.lastSyncedAt {
                LabeledContent("Last synced", value: last.formatted(date: .abbreviated, time: .shortened))
            }
            if sync.hasBundledOAuthClient {
                Label("Margins iPadOS OAuth client configured", systemImage: "checkmark.shield")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField(
                sync.hasBundledOAuthClient ? "Custom iOS OAuth Client ID (optional)" : "iOS OAuth Client ID",
                text: $iosClientID
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .onChange(of: iosClientID) { _, newValue in
                sync.oauthConfig = GoogleOAuthConfig(clientID: newValue.trimmingCharacters(in: .whitespacesAndNewlines), clientSecret: "")
            }
            if sync.isConnected {
                Button("Sync Now") { Task { await sync.syncNow() } }
                    .disabled(sync.status == .syncing)
                Button("Disconnect Google Drive", role: .destructive) { sync.disconnectGoogleDrive() }
            } else if sync.isSigningIn {
                Button("Cancel Sign-In") { sync.cancelSignIn() }
            } else {
                Button("Sign in with Google") { startGoogleSignIn() }
                    .disabled(sync.isSigningIn)
            }
            if let error = sync.lastError, !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            LabeledContent("Library folder") {
                Text(AppState.documentsFolder.lastPathComponent).foregroundStyle(.secondary)
            }
        } header: {
            Text("Google Drive Sync")
        } footer: {
            Text("Documents in the Margins library sync with Google Drive. Use the iOS OAuth client ID from the same Google Cloud project as macOS Margins.")
        }
    }

    private var statusDescription: String {
        if sync.isSigningIn { return "Waiting for Google sign-in…" }
        switch sync.status {
        case .disconnected: return "Not connected (local-only)"
        case .synced: return "Connected · Synced"
        case .syncing: return "Syncing…"
        case .offline(let pending): return pending > 0 ? "Offline (\(pending) queued)" : "Offline"
        case .conflict(let count): return "\(count) conflict\(count == 1 ? "" : "s") need attention"
        case .error(let msg): return "Error: \(msg)"
        }
    }

    private func startGoogleSignIn() {
        let trimmed = iosClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        sync.oauthConfig = GoogleOAuthConfig(clientID: trimmed, clientSecret: "")
        guard sync.hasOAuthClient else {
            sync.lastError = "Enter a Google iOS OAuth Client ID above first (create an iOS OAuth 2.0 client ID for bundle ID app.getmargins.ipad in Google Cloud Console)."
            return
        }
        sync.connectGoogleDrive()
    }
}
