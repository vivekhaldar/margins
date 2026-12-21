import MarginsCore
import MarginsShared
import SwiftUI

struct IPadIntentPane: View {
    @ObservedObject var state: AppState
    @Binding var draft: String
    var onOpenSettings: () -> Void = {}
    var onDismiss: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            providerHeader
            Divider()
            intentList
            Divider()
            composer
        }
        .onChange(of: state.instructionRevealRequest) { _, _ in
            if let id = state.revealedIntentID,
               let intent = state.doc.intents.first(where: { $0.id == id }) {
                state.reveal(step: intent.step)
            }
        }
    }

    private var providerHeader: some View {
        HStack {
            Image(systemName: "sparkles").foregroundStyle(.secondary)
            if let provider = state.activeProvider, !provider.baseURL.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.name).font(.subheadline.weight(.medium))
                    if !provider.model.isEmpty {
                        Text(provider.model).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } else {
                Button("Configure endpoint in Settings", action: onOpenSettings).font(.subheadline)
            }
            Spacer()
            if state.busy {
                ProgressView().controlSize(.small)
                Button("Stop", role: .destructive) { state.stopAll() }.font(.caption)
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Agent Panel")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var intentList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if instructionIntents.isEmpty {
                        Text("Write a prompt in the document and tap Run Prompt, or describe an edit here. Hardware keyboard: ⌘↩.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.top, 16)
                    } else {
                        ForEach(instructionIntents.reversed()) { intent in
                            intentCard(intent)
                                .id(intent.id)
                        }
                    }
                }
                .padding(12)
            }
            .onChange(of: state.revealedIntentID) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var instructionIntents: [Intent] {
        state.doc.intents.filter { $0.kind == .instruction }
    }

    private func intentCard(_ intent: Intent) -> some View {
        let revealed = state.revealedIntentID == intent.id
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(intent.text).font(.subheadline).lineLimit(3)
                Spacer()
                statusBadge(for: intent.status)
            }
            if intent.status == .working, let thought = state.liveThought[intent.step], !thought.isEmpty {
                Text(thought).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
            if let reply = intent.reply, !reply.isEmpty {
                Text(reply).font(.caption).foregroundStyle(.secondary)
            }
            if !intent.summary.isEmpty {
                Text(intent.summary).font(.caption).foregroundStyle(.secondary)
            }
            if let error = intent.error, !error.isEmpty {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            if intent.status == .working {
                Button("Stop") { state.stop(step: intent.step) }.font(.caption)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(revealed ? Color.accentColor.opacity(0.14) : Color(.secondarySystemBackground))
        )
        .onTapGesture {
            state.revealedIntentID = intent.id
            state.reveal(step: intent.step)
            if let thread = intent.thread { state.openThread(thread) }
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            TextEditor(text: $draft)
                .frame(minHeight: 68, maxHeight: 140)
                .padding(6)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text("⌘↩ to send").font(.caption2).foregroundStyle(.tertiary)
                Spacer()
                Button(action: submitDraft) {
                    Label("Send", systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || state.busy)
            }
        }
        .padding(12)
    }

    private func submitDraft() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draft = ""
        if state.isCloudTarget {
            state.submitCloud(trimmed)
        } else {
            state.submit(trimmed)
        }
    }

    @ViewBuilder
    private func statusBadge(for status: Intent.Status) -> some View {
        switch status {
        case .working:
            ProgressView().controlSize(.mini)
        case .pending:
            Text("Pending").font(.caption2).foregroundStyle(.orange)
        case .reviewed, .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.caption)
        }
    }
}
