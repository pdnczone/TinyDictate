import AppKit
import SwiftUI

// MARK: - Fields

private struct FlatField: View {
    let prompt: String
    @Binding var text: String
    /// Bump to move the caret here.
    var focusRequest = 0
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: TD.controlRadius, style: .continuous)
        TextField(prompt, text: $text, prompt: Text(prompt).foregroundColor(TD.ink2))
            .textFieldStyle(.plain).labelsHidden().font(.row)
            .focused($focused)
            .onSubmit(onSubmit)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(shape.fill(TD.fill))
            .overlay(shape.strokeBorder(focused ? TD.accent : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .onChange(of: focusRequest) { _ in focused = true }
    }
}

/// The system search field, with Persian in its own typeface.
private struct SearchField: NSViewRepresentable {
    @Binding var text: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.font = TDTypeface.font(13, .regular)
        field.placeholderString = "Search"
        field.setAccessibilityLabel("Search history")
        field.delegate = context.coordinator
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }
    }
}

// MARK: - Dictionary

struct DictionaryPane: View {
    @ObservedObject var controller: DictationController
    @ViewState private var term = ""
    @ViewState private var replacement = ""
    @ViewState private var added = 0

    private var cleanTerm: String { term.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        let words = controller.settings.customWords
        PaneScroll {
            SettingsGroup(note: "For names and terms that come out wrong. Leave the second field empty to make a word easier to recognize") {
                HStack(spacing: 8) {
                    FlatField(prompt: "Word or how it sounds", text: $term, focusRequest: added, onSubmit: add)
                    Image(systemName: "arrow.right").font(.system(size: 13)).foregroundStyle(TD.ink2).frame(width: 16).accessibilityHidden(true)
                    FlatField(prompt: "Write as (optional)", text: $replacement, onSubmit: add)
                    Button("Add", action: add).buttonStyle(FlatButtonStyle(kind: .primary)).disabled(cleanTerm.isEmpty)
                }
                .padding(8)
            }
            SettingsGroup(words.isEmpty ? nil : words.count == 1 ? "1 word" : "\(words.count) words") {
                if words.isEmpty {
                    EmptyNote(title: "No words yet", detail: "Try «تیتری کد» written as T3 Code")
                }
                ForEach(words) { entry in
                    WordRow(entry: entry) { controller.removeCustomWord(entry) }
                    if entry.id != words.last?.id { Hairline() }
                }
            }
        }
    }

    private func add() {
        guard !cleanTerm.isEmpty else { return }
        let target = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        // Re-adding a word edits it instead of leaving two rules that fight.
        if let index = controller.settings.customWords.firstIndex(where: { $0.term == cleanTerm }) {
            controller.settings.customWords[index].replacement = target
        } else {
            controller.addCustomWord(term: cleanTerm, replacement: target)
        }
        term = ""
        replacement = ""
        added += 1
    }
}

private struct WordRow: View {
    let entry: CustomWordEntry
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // The same columns as the fields above, so a new word lands under where it was typed.
            Text(directed(entry.term)).lineLimit(1).padding(.leading, 8).frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right").font(.system(size: 13)).foregroundStyle(TD.ink2)
                .opacity(entry.replacement.isEmpty ? 0 : 1)
                .frame(width: 16)
            Text(directed(entry.replacement)).lineLimit(1).padding(.leading, 8).frame(maxWidth: .infinity, alignment: .leading)
            IconButton(symbol: "trash", label: "Delete \(entry.term)", action: delete).frame(width: 60, alignment: .trailing)
        }
        .padding(.horizontal, 8)
        .frame(height: 40)
        .contextMenu { Button("Delete", role: .destructive, action: delete) }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Delete", delete)
    }
}

// MARK: - History

struct HistoryPane: View {
    @ObservedObject var controller: DictationController
    @ViewState private var query = ""
    @ViewState private var confirmingClear = false

    private var results: [TranscriptEntry] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return controller.history }
        return controller.history.filter {
            $0.text.localizedCaseInsensitiveContains(needle) || $0.appName.localizedCaseInsensitiveContains(needle)
        }
    }

    var body: some View {
        let stats = controller.stats
        let results = results
        PaneScroll {
            SettingsGroup {
                HStack(spacing: 0) {
                    figure(TDFormat.readout(stats.totalWords), "Words")
                    divider
                    figure(TDFormat.readout(stats.totalSessions), "Sessions")
                    divider
                    figure(stats.averageSpeedMultiplier > 0 ? "\(Int(stats.averageSpeedMultiplier.rounded()))×" : "0×", "Average speed")
                        .help("Times faster than speaking")
                }
                .padding(.vertical, 16)
            }
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    SearchField(text: $query)
                    Button("Clear All…") { confirmingClear = true }
                        .buttonStyle(FlatButtonStyle(kind: .destructive))
                        .disabled(controller.history.isEmpty)
                }
                LazyVStack(spacing: 0) {
                    if results.isEmpty {
                        if controller.history.isEmpty {
                            EmptyNote(title: "No transcripts yet", detail: controller.settings.triggerMode.instruction(for: controller.settings.hotkey))
                        } else {
                            EmptyNote(title: "No results", detail: "Nothing matches “\(query)”")
                        }
                    }
                    ForEach(results) { entry in
                        HistoryRow(entry: entry, copy: { controller.copyTranscript(entry) }, delete: { controller.deleteTranscript(entry) })
                        if entry.id != results.last?.id { Hairline() }
                    }
                }
                .card()
            }
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmingClear) {
            Button("Clear All", role: .destructive, action: controller.clearHistory)
            Button("Cancel", role: .cancel) {}
        } message: { Text("Transcripts and statistics are deleted for good") }
    }

    private func figure(_ value: String, _ caption: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.heading)
            Text(caption).font(.note).foregroundStyle(TD.ink2)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
    private var divider: some View { Rectangle().fill(TD.hairline).frame(width: 1, height: 36) }
}

private struct HistoryRow: View {
    let entry: TranscriptEntry
    let copy: () -> Void
    let delete: () -> Void
    @ViewState private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(directed(entry.text))
                    .lineSpacing(4)
                    .lineLimit(expanded ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(entry.caption(speed: true)).font(.note).foregroundStyle(TD.ink2).lineLimit(1)
                    .help(entry.timestamp.formatted(date: .abbreviated, time: .shortened))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Persian entries start at the right edge, English ones at the left.
            .naturalDirection(for: entry.text)
            .contentShape(Rectangle())
            .onTapGesture { expanded.toggle() }
            HStack(spacing: 0) {
                CopyButton(action: copy)
                IconButton(symbol: "trash", label: "Delete", action: delete)
            }
        }
        .padding(.leading, TD.gutter)
        .padding(.trailing, 10)
        .padding(.vertical, 12)
        .contextMenu {
            Button("Copy", action: copy)
            Button("Delete", role: .destructive, action: delete)
        }
        .accessibilityAction(named: "Copy", copy)
        .accessibilityAction(named: "Delete", delete)
    }
}

// MARK: - Models

struct ModelsPane: View {
    @ObservedObject var controller: DictationController
    @ViewState private var confirmingReset = false

    var body: some View {
        PaneScroll {
            SettingsGroup("TinyASR") {
                EngineGraphic(files: controller.modelFiles)
                Hairline(inset: 0)
                if let problem = controller.modelLoadError {
                    AttentionRow(title: "Models failed to load", detail: problem) { EmptyView() }
                    Hairline()
                }
                ForEach(controller.modelFiles) { file in
                    fileRow(file)
                    Hairline()
                }
                SettingsRow(title: "Total size") {
                    HStack(spacing: 8) {
                        Text(TDFormat.megabytes(controller.modelFiles.reduce(0) { $0 + $1.sizeBytes })).fixedSize().padding(.trailing, 8)
                        Button("Open Folder", action: controller.openModelsFolder).buttonStyle(FlatButtonStyle())
                        Button("Reload", action: controller.reloadModels).buttonStyle(FlatButtonStyle())
                            .disabled(controller.isListening || controller.isTranscribing)
                    }
                }
            }
            SettingsGroup("Performance") {
                SettingsRow(title: "Recognition") {
                    Segmented(label: "Recognition", options: [(4, "High accuracy · Beam 4"), (1, "Fastest · Beam 1")],
                              selection: $controller.settings.beamWidth)
                        .frame(width: 356)
                }
                Hairline()
                SettingsRow(title: "CPU threads", detail: "\(ProcessInfo.processInfo.activeProcessorCount) cores on this Mac") {
                    PopUp(label: "CPU threads", options: (1...ProcessInfo.processInfo.activeProcessorCount).map { ($0, String($0)) },
                          selection: $controller.settings.threadCount)
                        .frame(width: 80)
                }
                Hairline()
                SettingsRow(title: "Default settings", detail: "Your dictionary and history stay") {
                    Button("Reset…") { confirmingReset = true }.buttonStyle(FlatButtonStyle())
                }
            }
        }
        .confirmationDialog("Reset all settings?", isPresented: $confirmingReset) {
            Button("Reset", role: .destructive, action: reset)
            Button("Cancel", role: .cancel) {}
        } message: { Text("The key, sounds, widget and engine return to their defaults") }
    }

    private func fileRow(_ file: ModelFileStatus) -> some View {
        HStack(spacing: 12) {
            StatusDot(color: file.isPresent ? TD.good : TD.warn)
            Text(Self.describe(file)).lineLimit(1)
            Spacer(minLength: 0)
            Text(file.filename).font(.file).foregroundStyle(TD.ink2)
            Text(file.isPresent ? TDFormat.megabytes(file.sizeBytes) : "Missing")
                .foregroundStyle(file.isPresent ? TD.ink : TD.warn)
                .frame(width: 72, alignment: .trailing)
        }
        .padding(.horizontal, TD.gutter)
        .frame(height: 40)
        .accessibilityElement(children: .combine)
    }

    /// Core's resetSettings() also wipes the user's dictionary, which nobody expects from "defaults".
    private func reset() {
        var defaults = DictationSettings()
        defaults.customWords = controller.settings.customWords
        controller.settings = defaults
    }

    private static func describe(_ file: ModelFileStatus) -> String {
        switch file.filename {
        case "fa.tzf": "Persian speech"
        case "en-fa.tzf": "English and Persian speech"
        case "silero_vad.onnx": "Speech detection"
        case "tinypar.tpar": "Paragraphs"
        case "tinylid.bin": "Language detection"
        default: file.description
        }
    }
}
