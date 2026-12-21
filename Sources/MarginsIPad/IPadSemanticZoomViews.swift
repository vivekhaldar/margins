import MarginsCore
import MarginsShared
import SwiftUI

struct IPadSemanticZoomControl: View {
    @ObservedObject var state: AppState
    @State private var showingPopover = false
    @State private var preview = 100.0
    @State private var editing = false

    private var disabled: Bool {
        state.busy || (state.semanticZoomStop.rawValue == 100
            && (!state.canSemanticZoom || state.semanticZoomSourceWordCount < SemanticZoomStop.minimumWordCount))
    }

    var body: some View {
        Button {
            preview = Double(state.semanticZoomStop.rawValue)
            showingPopover.toggle()
        } label: {
            Text("Size \(state.semanticZoomStop.rawValue)%")
                .monospacedDigit()
        }
        .disabled(disabled)
        .accessibilityLabel("Document size")
        .popover(isPresented: $showingPopover) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Document size")
                    Spacer()
                    Text("\(Int(preview.rounded()))% · \(SemanticZoomStop.nearest(to: preview).label)")
                        .monospacedDigit()
                }
                Slider(value: $preview, in: 10...100) { isEditing in
                    editing = isEditing
                    if !isEditing { commitPreview() }
                }
                .disabled(disabled)
                HStack(spacing: 6) {
                    ForEach(SemanticZoomStop.allCases.reversed(), id: \.rawValue) { stop in
                        let selected = state.semanticZoomStop == stop
                        Button("\(stop.rawValue)%") {
                            preview = Double(stop.rawValue)
                            if stop != state.semanticZoomStop { state.setSemanticZoom(stop) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .tint(selected ? .accentColor : nil)
                        .fontWeight(selected ? .semibold : .regular)
                        .disabled(disabled)
                    }
                }
                Text(helpText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(width: 320)
        }
        .onChange(of: state.semanticZoomStop.rawValue) { _, value in
            if !editing { preview = Double(value) }
        }
    }

    private var helpText: String {
        if state.semanticZoomSourceWordCount < SemanticZoomStop.minimumWordCount, state.semanticZoomStop == .full {
            return "Semantic zoom needs at least 200 words; this document has \(state.semanticZoomSourceWordCount)."
        }
        return "Drag or tap a stop (10%–100%). Summaries are read-only."
    }

    private func commitPreview() {
        guard !disabled else { return }
        let stop = SemanticZoomStop.nearest(to: preview)
        preview = Double(stop.rawValue)
        if stop != state.semanticZoomStop { state.setSemanticZoom(stop) }
    }
}

struct IPadSemanticZoomBanner: View {
    @ObservedObject var state: AppState

    private var canUseSummary: Bool {
        state.semanticZoomHTML != nil && !state.semanticZoomLoading && state.semanticZoomError == nil && !state.busy
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "text.badge.minus")
                Text("\(state.semanticZoomStop.rawValue)% · Read-only summary").fontWeight(.medium)
                Spacer()
                Text("\(state.semanticZoomWordCount) of \(state.semanticZoomSourceWordCount) words")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Button("Full document") { state.setSemanticZoom(.full) }
            }
            if state.semanticZoomLoading {
                loadingStatus
            } else if let error = state.semanticZoomError {
                Text(error).foregroundStyle(.red)
                Button("Try again") { state.regenerateSemanticZoom() }.disabled(state.busy)
            } else {
                summaryActions
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var loadingStatus: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Generating summary…")
                if let started = state.semanticZoomStartedAt {
                    TimelineView(.periodic(from: started, by: 1)) { context in
                        let seconds = max(0, Int(context.date.timeIntervalSince(started)))
                        Text("\(seconds)s elapsed").monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Cancel") { state.cancelSemanticZoom() }
            }
            if let status = state.semanticZoomStatus {
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var summaryActions: some View {
        HStack(spacing: 10) {
            Menu("Copy") {
                Button("Copy Markdown") { state.copySemanticZoomMarkdown() }
                Button("Copy Rich Text") { state.copySemanticZoomRichText() }
            }
            .disabled(!canUseSummary)
            Menu("Use summary") {
                Button("Replace current document") { state.replaceWithSemanticZoom() }
                Button("Duplicate as new document") { state.duplicateSemanticZoom() }
            }
            .disabled(!canUseSummary)
            Spacer()
            Button("Regenerate") { state.regenerateSemanticZoom() }
                .disabled(state.busy || !state.canSemanticZoom)
        }
    }
}
