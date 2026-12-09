import AppKit
import MarginsCore
import MarginsShared
import SwiftUI

/// Unobtrusive toolbar pill that appears only when an update is available, in progress, waiting for agents, or errored.
struct UpdateStatusPill: View {
    @ObservedObject var updater: UpdateController
    @StateObject private var showPopover = Local(false)

    var body: some View {
        if updater.phase.isToolbarVisible {
            Button {
                showPopover.value.toggle()
            } label: {
                Label(pillLabel, systemImage: pillIcon)
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(pillColor)
            }
            .help(pillHelp)
            .popover(isPresented: $showPopover.value, arrowEdge: .bottom) {
                UpdatePopoverContent(updater: updater, dismissPopover: { showPopover.value = false })
                    .padding(14)
                    .frame(width: 310)
            }
        }
    }

    private var pillLabel: String {
        switch updater.phase {
        case .available(let release, _):
            return "Update \(release.version)"
        case .downloading(_, let progress, _):
            return "Updating \(Int((progress * 100).rounded()))%"
        case .verifying:
            return "Verifying…"
        case .staging:
            return "Staging…"
        case .waitingForAgents(_, _, let count):
            return count > 0 ? "Update Ready (\(count))" : "Restarting…"
        case .restarting:
            return "Restarting…"
        case .error:
            return "Update Error"
        case .idle, .checking:
            return ""
        }
    }

    private var pillIcon: String {
        switch updater.phase {
        case .available:
            return "arrow.down.circle.fill"
        case .downloading, .verifying, .staging, .restarting:
            return "arrow.triangle.2.circlepath"
        case .waitingForAgents:
            return "clock.badge.checkmark"
        case .error:
            return "exclamationmark.triangle.fill"
        case .idle, .checking:
            return "arrow.down.circle"
        }
    }

    private var pillColor: Color {
        switch updater.phase {
        case .available, .downloading, .verifying, .staging, .restarting:
            return .accentColor
        case .waitingForAgents:
            return .orange
        case .error:
            return .red
        case .idle, .checking:
            return .secondary
        }
    }

    private var pillHelp: String {
        switch updater.phase {
        case .available(let release, _):
            return "Margins \(release.version) is available"
        case .waitingForAgents(let release, _, let count):
            return "Margins \(release.version) is ready — waiting for \(count) agent\(count == 1 ? "" : "s")"
        case .error(_, let msg):
            return "Update error: \(msg)"
        default:
            return "Software update status"
        }
    }
}

private struct UpdatePopoverContent: View {
    @ObservedObject var updater: UpdateController
    let dismissPopover: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch updater.phase {
            case .available(let release, let eligible):
                availableView(release: release, eligible: eligible)
            case .downloading(let release, let progress, let stage):
                progressView(title: "Updating to \(release.version)", stage: stage, progress: progress)
            case .verifying(let release, let stage):
                progressView(title: "Updating to \(release.version)", stage: stage, progress: nil)
            case .staging(let release):
                progressView(title: "Updating to \(release.version)", stage: "Staging app bundle…", progress: nil)
            case .waitingForAgents(let release, _, let count):
                waitingView(release: release, count: count)
            case .restarting(let release):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Restarting Margins to finish updating to \(release.version.description)…")
                        .font(.callout)
                }
            case .error(let release, let message):
                errorView(release: release, message: message)
            case .idle, .checking:
                Text("Margins \(updater.currentVersion.description) is up to date.")
                    .font(.callout)
            }
        }
    }

    @ViewBuilder
    private func availableView(release: UpdateRelease, eligible: UpdateInstallEligibility) -> some View {
        HStack {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
            Text("Margins \(release.version.description) Available")
                .fontWeight(.semibold)
            Spacer()
        }
        Text("Current version: \(updater.currentVersion.description) → \(release.version.description)")
            .font(.caption)
            .foregroundStyle(.secondary)

        let summary = UpdateEligibility.summarizeReleaseNotes(release.notes)
        if !summary.isEmpty {
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(6)
        }

        if case .ineligible(let reason) = eligible {
            Text(reason.userMessage)
                .font(.caption)
                .foregroundStyle(.orange)
        }

        Button("View Release Notes on GitHub") {
            updater.openReleasePage(release)
        }
        .buttonStyle(.link)
        .font(.caption)

        Divider()

        HStack(spacing: 8) {
            if eligible.isEligible {
                Button("Update & Restart") {
                    updater.startUpdate(release)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else {
                Button("Open Release Page") {
                    updater.openReleasePage(release)
                    dismissPopover()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            Spacer()
            Button("Later") {
                updater.dismissForNow()
                dismissPopover()
            }
            .controlSize(.small)
            Button("Skip") {
                updater.skipVersion(release.version)
                dismissPopover()
            }
            .controlSize(.small)
            .help("Skip this version")
        }
    }

    @ViewBuilder
    private func progressView(title: String, stage: String, progress: Double?) -> some View {
        Text(title).fontWeight(.semibold)
        if let progress {
            ProgressView(value: progress)
        } else {
            ProgressView().controlSize(.small)
        }
        Text(stage)
            .font(.caption)
            .foregroundStyle(.secondary)
        HStack {
            Spacer()
            Button("Cancel") {
                updater.cancelUpdate()
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func waitingView(release: UpdateRelease, count: Int) -> some View {
        HStack {
            Image(systemName: "clock.badge.checkmark").foregroundStyle(.orange)
            Text("Update \(release.version.description) Ready")
                .fontWeight(.semibold)
            Spacer()
        }
        if count > 0 {
            Text("Update \(release.version.description) ready — restarting after \(count) agent\(count == 1 ? "" : "s") finish.")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            Text("All agents finished — restarting Margins shortly…")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        HStack {
            Spacer()
            Button("Cancel Update") {
                updater.cancelUpdate()
                dismissPopover()
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func errorView(release: UpdateRelease?, message: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text("Update Failed")
                .fontWeight(.semibold)
            Spacer()
        }
        Text(message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(4)
        Divider()
        HStack(spacing: 8) {
            Button("Retry") {
                if let release, updater.installEligibility.isEligible {
                    updater.startUpdate(release)
                } else {
                    Task { await updater.checkForUpdates(userInitiated: true) }
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            if let release {
                Button("Open Release Page") {
                    updater.openReleasePage(release)
                    dismissPopover()
                }
                .controlSize(.small)
            }
            Spacer()
        }
    }
}

struct UpdatesSettingsTab: View {
    @EnvironmentObject var updater: UpdateController

    var body: some View {
        Form {
            Section("Software Updates") {
                Toggle("Automatically check for updates", isOn: $updater.automaticChecksEnabled)
                LabeledContent("Current version", value: updater.currentVersion.description)
                LabeledContent("Last checked") {
                    if let last = updater.lastCheckedAt {
                        Text(last.formatted(date: .abbreviated, time: .shortened))
                    } else {
                        Text("Never").foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 10) {
                    Button("Check for Updates") {
                        Task { await updater.checkForUpdates(userInitiated: true) }
                    }
                    .disabled(updater.phase == .checking || updater.isBusyInstalling())

                    if case .available(let release, let eligible) = updater.phase {
                        if eligible.isEligible {
                            Button("Update & Restart to \(release.version.description)") {
                                updater.startUpdate(release)
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button("Open Release Page") {
                                updater.openReleasePage(release)
                            }
                        }
                    }
                    if updater.phase == .checking {
                        ProgressView().controlSize(.small)
                    }
                }
                if let status = updater.lastManualCheckStatus {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if case .ineligible(let reason) = updater.installEligibility {
                    Text(reason.userMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
