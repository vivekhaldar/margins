import Combine
import MarginsCore
import MarginsShared
import SwiftUI

@main
struct MarginsIPadApp: App {
    init() {
        PlatformRuntime.services = IPadPlatformServices.shared
        PlatformRuntime.syncDocumentHost = IPadDocumentHost.shared
        IPadLibrary.prepare()
        IPadAgentNotifications.shared.install()
    }

    var body: some Scene {
        WindowGroup(for: URL.self) { $url in
            IPadDocumentScene(url: $url)
        }
        .commands { IPadCommands() }
    }
}

/// Owns the document `AppState` for one scene. `StateObject` creates this once;
/// constructing `AppState` in the scene `init` leaked extra watchers on every re-init.
@MainActor
final class IPadSceneModel: ObservableObject {
    let state: AppState
    private var stateSink: AnyCancellable?

    init(url: URL?) {
        IPadLibrary.prepare()
        let initialURL = url ?? IPadLibrary.initialDocumentURL()
        let appState = AppState(restoreLastDocument: false, untitledURL: initialURL)
        #if DEBUG
        IPadConfigBootstrap.applyIfPresent(to: appState)
        #endif
        if FileManager.default.fileExists(atPath: initialURL.path) {
            appState.open(initialURL)
        } else {
            appState.saveNow(includeEmpty: true)
        }
        IPadDocumentHost.shared.register(appState)
        state = appState
        stateSink = appState.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }
}

struct IPadDocumentScene: View {
    @Binding var url: URL?
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model: IPadSceneModel
    @ObservedObject private var sync = SyncController.shared

    init(url: Binding<URL?>) {
        _url = url
        _model = StateObject(wrappedValue: IPadSceneModel(url: url.wrappedValue))
    }

    private var state: AppState { model.state }

    var body: some View {
        IPadContentView(state: state)
            .onOpenURL { incoming in
                openIncomingURL(incoming)
            }
            .onChange(of: scenePhase) { _, newPhase in
                handleScenePhase(newPhase)
            }
            .onChange(of: state.fileURL) { _, newURL in
                url = newURL
            }
            .onAppear {
                IPadDocumentHost.shared.markActive(state)
            }
            .onDisappear {
                IPadDocumentHost.shared.unregister(state)
            }
    }

    private func handleScenePhase(_ phase: ScenePhase) {
        switch phase {
        case .background:
            Task {
                await IPadDocumentHost.shared.flushAll()
                await sync.flushPendingPushes()
            }
        case .active:
            #if DEBUG
            IPadConfigBootstrap.applyIfPresent(to: state)
            #endif
            IPadDocumentHost.shared.markActive(state)
            sync.refreshLocalLibrary()
            if sync.isConnected {
                Task { await sync.syncNow() }
            }
            IPadDocumentHost.shared.reconcileAfterBecomingActive()
        default:
            break
        }
    }

    private func openIncomingURL(_ incoming: URL) {
        let accessed = incoming.startAccessingSecurityScopedResource()
        defer { if accessed { incoming.stopAccessingSecurityScopedResource() } }
        if incoming.pathExtension.lowercased() == MarginsDocument.fileExtension,
           let dest = IPadLibrary.importFile(from: incoming) ?? (FileManager.default.fileExists(atPath: incoming.path) ? incoming : nil) {
            state.open(dest)
        } else {
            state.open(incoming)
        }
    }
}
