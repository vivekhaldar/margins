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
    }

    private var providerHeader: some View {
        HStack {
            Image(systemName: "sparkles")
                .foregroundStyle(.secondary)
            if let provider = state.activeProvider, !provider.baseURL.isEmpty {
                VStack(alignment: .leading, spacing: 1) {
                    Text(provider.name)
                        .font(.subheadline.weight(.medium))
                    if !provider.model.isEmpty {
                        Text(provider.model)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } else {
                Button("Configure endpoint in Settings", action: onOpenSettings)
                    .font(.subheadline)
            }
            Spacer()
            if !state.running.isEmpty {
                ProgressView()
                    .controlSize(.small)
                Button("Stop", role: .destructive) {
                    for step in state.running.keys {
                        state.stop(step: step)
                    }
                }
                .font(.caption)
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
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                if state.doc.intents.isEmpty {
                    Text("Describe an edit, expansion, or restructure for this document. Press ⌘↵ on a hardware keyboard or tap Send.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.top, 16)
                } else {
                    ForEach(state.doc.intents.reversed()) { intent in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(intent.text)
                                    .font(.subheadline)
                                    .lineLimit(3)
                                Spacer()
                                statusBadge(for: intent.status)
                            }
                            if !intent.summary.isEmpty {
                                Text(intent.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let error = intent.error, !error.isEmpty {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        }
                        .padding(10)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .padding(12)
        }
    }

    private var composer: some View {
        VStack(spacing: 8) {
            TextEditor(text: $draft)
                .frame(minHeight: 68, maxHeight: 140)
                .padding(6)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Text("⌘↵ to send")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button {
                    submitDraft()
                } label: {
                    Label("Send", systemImage: "arrow.up.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !state.running.isEmpty)
            }
        }
        .padding(12)
    }

    private func submitDraft() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        draft = ""
        state.submit(trimmed)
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
