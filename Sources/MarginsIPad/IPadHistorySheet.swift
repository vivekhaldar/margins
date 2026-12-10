import MarginsCore
import MarginsShared
import SwiftUI

struct IPadHistorySheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if state.doc.versions.isEmpty {
                    Text("No saved versions yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.doc.versions.reversed()) { version in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(version.slug.isEmpty ? "Snapshot" : version.slug)
                                    .font(.headline)
                                Spacer()
                                Text(version.createdAt, style: .relative)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if !version.detail.isEmpty {
                                Text(version.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            HStack(spacing: 12) {
                                Button("Preview") {
                                    state.preview(version)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                Button("Restore") {
                                    state.restore(version)
                                    dismiss()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                            .padding(.top, 4)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Version History")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        state.returnToLatest()
                        dismiss()
                    }
                }
            }
        }
    }
}
