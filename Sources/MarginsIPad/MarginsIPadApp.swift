import MarginsCore
import MarginsShared
import SwiftUI

@main
struct MarginsIPadApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var state: AppState
    @ObservedObject private var sync = SyncController.shared

    init() {
        PlatformRuntime.services = IPadPlatformServices.shared
        PlatformRuntime.syncDocumentHost = IPadDocumentHost.shared
        let initialURL = Self.initialDocumentURL()
        let appState = AppState(restoreLastDocument: false, untitledURL: initialURL)
        #if DEBUG
        IPadConfigBootstrap.applyIfPresent(to: appState)
        #endif
        if FileManager.default.fileExists(atPath: initialURL.path) {
            appState.open(initialURL)
        }
        IPadDocumentHost.shared.activeState = appState
        _state = StateObject(wrappedValue: appState)
    }

    var body: some Scene {
        WindowGroup {
            IPadContentView(state: state)
                .onOpenURL { url in
                    openIncomingURL(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    handleScenePhase(newPhase)
                }
        }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            Task {
                await state.editor.flushForSave()
                state.saveNow()
                await sync.flushPendingPushes()
            }
        case .active:
            #if DEBUG
            IPadConfigBootstrap.applyIfPresent(to: state)
            #endif
            sync.refreshLocalLibrary()
            if sync.isConnected {
                Task { await sync.syncNow() }
            }
            state.reloadFromExternalChange(state.fileURL)
        default:
            break
        }
    }

    private func openIncomingURL(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        state.open(url)
    }

    private static func initialDocumentURL() -> URL {
        let folder = IPadPlatformServices.shared.defaultSyncFolder()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let last = UserDefaults.standard.url(forKey: "ipadLastDocument"),
           FileManager.default.fileExists(atPath: last.path) {
            return last
        }
        return folder.appendingPathComponent("Untitled.margins")
    }
}
