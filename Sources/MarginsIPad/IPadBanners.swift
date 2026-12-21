import MarginsCore
import MarginsShared
import SwiftUI

struct IPadEditorBanners: View {
    @ObservedObject var state: AppState
    @ObservedObject private var sync = SyncController.shared
    var onOpenSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if sync.showOnboarding {
                IPadOnboardingBanner(sync: sync, onOpenSettings: onOpenSettings)
            }
            if state.pendingExternalChangeURL != nil {
                IPadExternalChangeBanner(
                    onMerge: { state.mergePendingExternalChange() },
                    onKeepLocal: { state.keepLocalOverExternalChange() },
                    onReload: { state.applyPendingExternalChange() }
                )
            }
            conflictBanner
            if let version = state.previewing {
                IPadPreviewBanner(state: state, version: version)
            }
            if state.semanticZoomStop.rawValue < 100 {
                IPadSemanticZoomBanner(state: state)
            }
            ForEach(state.permissionAsks.values.sorted(by: { $0.step < $1.step })) { ask in
                IPadPermissionBanner(state: state, ask: ask)
            }
            if state.pending.total > 0, state.semanticZoomStop == .full, state.previewing == nil {
                IPadPendingDiffBar(state: state)
            }
        }
    }

    @ViewBuilder
    private var conflictBanner: some View {
        if let entry = sync.entry(for: state.doc.id), entry.state == .conflict {
            let sidecar = sync.conflictSidecar(for: state.doc.id)
            let hunks = sidecar?.hunks ?? []
            let conflictName = entry.conflictFilename ?? sidecar?.conflictFilename
            if !hunks.isEmpty || conflictName != nil {
                IPadConflictBanner(
                    conflictCount: hunks.count,
                    conflictFilename: conflictName,
                    onPrevious: { state.navigateConflict(delta: -1) },
                    onNext: { state.navigateConflict(delta: 1) },
                    onKeepAllMine: { state.resolveAllConflicts(keepMine: true) },
                    onKeepAllRemote: { state.resolveAllConflicts(keepMine: false) },
                    onOpenConflict: {
                        if let conflictName {
                            let url = AppState.documentsFolder.appendingPathComponent(conflictName)
                            IPadDocumentHost.shared.openSyncedDocument(at: url)
                        }
                    },
                    onDismiss: { sync.clearConflict(for: state.doc.id) }
                )
            }
        } else if !state.externalConflictHunks.isEmpty {
            IPadConflictBanner(
                conflictCount: state.externalConflictHunks.count,
                conflictFilename: nil,
                onPrevious: { state.navigateConflict(delta: -1) },
                onNext: { state.navigateConflict(delta: 1) },
                onKeepAllMine: { state.resolveAllConflicts(keepMine: true) },
                onKeepAllRemote: { state.resolveAllConflicts(keepMine: false) },
                onOpenConflict: {},
                onDismiss: { state.externalConflictHunks = [] }
            )
        }
    }
}

private struct IPadOnboardingBanner: View {
    @ObservedObject var sync: SyncController
    var onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "icloud")
            Text("Sync documents across devices with Google Drive, or keep everything on this iPad.")
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button("Sync with Google Drive…") {
                sync.dismissOnboarding()
                onOpenSettings()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Button("Keep Local") { sync.dismissOnboarding() }
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.12))
    }
}

private struct IPadExternalChangeBanner: View {
    let onMerge: () -> Void
    let onKeepLocal: () -> Void
    let onReload: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.triangle.2.circlepath")
            Text("This document changed on disk while you were editing. Your local edits were kept.")
                .font(.callout)
                .lineLimit(2)
            Spacer()
            Button("Merge", action: onMerge).controlSize(.small)
            Button("Keep Local", action: onKeepLocal).controlSize(.small)
            Button("Reload", action: onReload).controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private struct IPadConflictBanner: View {
    let conflictCount: Int
    let conflictFilename: String?
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onKeepAllMine: () -> Void
    let onKeepAllRemote: () -> Void
    let onOpenConflict: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            if conflictCount > 0 {
                Text("\(conflictCount) conflicting section\(conflictCount == 1 ? "" : "s")")
                    .font(.callout.weight(.medium))
                Spacer()
                Button(action: onPrevious) { Image(systemName: "chevron.up") }.controlSize(.small)
                Button(action: onNext) { Image(systemName: "chevron.down") }.controlSize(.small)
                Button("Keep Mine", action: onKeepAllMine).controlSize(.small)
                Button("Keep Remote", action: onKeepAllRemote).controlSize(.small)
                if conflictFilename != nil {
                    Button("Open Copy", action: onOpenConflict).controlSize(.small)
                }
            } else {
                Text("Sync conflict: local document kept; remote saved as “\(conflictFilename ?? "Conflict Copy")”.")
                    .font(.callout)
                    .lineLimit(2)
                Spacer()
                if conflictFilename != nil {
                    Button("Open Copy", action: onOpenConflict).controlSize(.small)
                }
                Button("Dismiss", action: onDismiss).controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.12))
    }
}

private struct IPadPreviewBanner: View {
    @ObservedObject var state: AppState
    let version: Version

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
            Text("Viewing v\(version.number) — \(version.slug)").lineLimit(1)
            Text(version.createdAt, style: .relative).foregroundStyle(.secondary)
            Spacer()
            Button("Return to latest") { state.returnToLatest() }
            Button("Restore this version") { state.restore(version) }
                .buttonStyle(.borderedProminent)
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

private struct IPadPermissionBanner: View {
    @ObservedObject var state: AppState
    let ask: PermissionAsk

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: ask.request.kind.symbol).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(ask.request.title).font(.callout.weight(.semibold)).lineLimit(1)
                if !ask.request.detail.isEmpty {
                    Text(ask.request.detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Button("Allow") { state.answerPermission(step: ask.step, .allowOnce) }
            Button("Allow all") { state.answerPermission(step: ask.step, .allowAlways) }
            Button("Deny") { state.answerPermission(step: ask.step, .deny) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
    }
}

private struct IPadPendingDiffBar: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 12) {
            Text("\(state.pending.total) proposed \(state.pending.total == 1 ? "change" : "changes")")
                .font(.subheadline.weight(.medium))
            Spacer()
            Button("Reject All", role: .destructive) { state.reviewAll(accept: false) }
                .buttonStyle(.bordered)
            Button("Accept All") { state.reviewAll(accept: true) }
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}
