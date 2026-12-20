import MarginsCore
import MarginsShared
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

struct IPadAppearanceSettings: View {
    @ObservedObject var state: AppState
    @ObservedObject private var store = ThemeStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var showThemeImporter = false

    private var families: [String] { UIFont.familyNames.sorted() }
    private var scheme: ThemeColorScheme { colorScheme == .dark ? .dark : .light }

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $state.appearanceMode) {
                    ForEach(AppearanceMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section("Theme") {
                ForEach(store.themes) { theme in
                    Button {
                        state.selectedThemeID = theme.id
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: theme.id == state.activeTheme.id ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(theme.id == state.activeTheme.id ? Color.accentColor : Color.secondary)
                            swatches(theme)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(theme.name).foregroundStyle(.primary)
                                if let author = theme.author, !author.isEmpty {
                                    Text(author).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if let badge = theme.modeBadge {
                                Text(badge).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Button("Import Theme JSON…") { showThemeImporter = true }
            }
            Section("Document Font") {
                fontPicker("Font family", selection: $state.fontPreferences.documentFont)
            }
            Section("Interface Font") {
                fontPicker("Font family", selection: $state.fontPreferences.uiFont)
            }
            Section("Zen Mode") {
                Toggle("Typewriter scrolling", isOn: $state.zenTypewriter)
                Toggle("Paragraph focus", isOn: $state.zenParagraphFocus)
            }
            Section {
                Button("Reset Fonts to Defaults") { state.fontPreferences = FontPreferences() }
                    .disabled(state.fontPreferences == FontPreferences())
            }
        }
        .navigationTitle("Appearance")
        .fileImporter(isPresented: $showThemeImporter, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            importThemes(result)
        }
    }

    private func fontPicker(_ label: String, selection: Binding<String>) -> some View {
        Picker(label, selection: selection) {
            Text("Default (Theme or System)").tag(FontPreferences.systemDefault)
            Text("System Sans").tag(FontPreferences.systemSans)
            Text("System Serif").tag(FontPreferences.systemSerif)
            Text("System Rounded").tag(FontPreferences.systemRounded)
            Text("System Monospace").tag(FontPreferences.systemMonospace)
            Divider()
            ForEach(families, id: \.self) { family in
                Text(family).tag(family)
            }
        }
    }

    private func swatches(_ theme: MarginsTheme) -> some View {
        let palette = theme.resolvedPalette(for: theme.palette(for: scheme) == nil ? (theme.supportedSchemes.first ?? scheme) : scheme)
        return HStack(spacing: 0) {
            ForEach(["canvasBg", "sheetBg", "ink", "accent", "insBorder"], id: \.self) { token in
                Color(hex: palette[token] ?? "#000000").frame(width: 14, height: 22)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)))
    }

    private func importThemes(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        let dir = ThemeStore.userThemesDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let dest = dir.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: url, to: dest)
        }
        store.reload()
    }
}

struct IPadNotificationsSettings: View {
    @AppStorage(AgentNotificationPreferences.notifyOnFinishKey) private var notifyOnFinish = true
    @AppStorage(AgentNotificationPreferences.playSoundKey) private var playSound = true
    @AppStorage(AgentNotificationPreferences.onlyWhenInBackgroundKey) private var onlyWhenInBackground = true
    @State private var authStatus: UNAuthorizationStatus = .notDetermined

    var body: some View {
        Form {
            Section("Agent Completion") {
                Toggle("Notify when an agent finishes", isOn: $notifyOnFinish)
                    .onChange(of: notifyOnFinish) { _, enabled in
                        guard enabled else { return }
                        IPadAgentNotifications.shared.requestAuthorizationIfNeeded(force: true)
                        Task { authStatus = await IPadAgentNotifications.shared.authorizationStatus() }
                    }
                Toggle("Play sound", isOn: $playSound).disabled(!notifyOnFinish)
                Toggle("Only when document is in background", isOn: $onlyWhenInBackground).disabled(!notifyOnFinish)
                Text("Notifications fire for instructions, selection threads, tracked-change refinements, and tool approval prompts. Cancelled runs never notify.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if authStatus == .denied {
                Section("System Permission") {
                    Text("Notifications are currently disabled for Margins in Settings.")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Open Notification Settings…") {
                        IPadAgentNotifications.shared.openSystemNotificationSettings()
                    }
                }
            }
        }
        .navigationTitle("Notifications")
        .task { authStatus = await IPadAgentNotifications.shared.authorizationStatus() }
    }
}
