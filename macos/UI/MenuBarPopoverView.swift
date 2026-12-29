import SwiftUI

/// Everything the popover can ask of the app shell. Focus handling lives in AppDelegate.
struct PopoverActions {
    var toggleDictation: () -> Void
    var openSettings: (SettingsTab?) -> Void
    var quit: () -> Void
}

/// Drawn straight on the system's popover material; it adds no surface of its own.
struct MenuBarPopoverView: View {
    static let width: CGFloat = 328
    @ObservedObject var controller: DictationController
    let actions: PopoverActions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(16)
            if !controller.isMicGranted {
                AttentionRow(title: "Microphone access is off") {
                    Button("Open", action: controller.openMicrophoneAccess).buttonStyle(FlatButtonStyle())
                }
            }
            if !controller.isAccessibilityGranted {
                AttentionRow(title: "Accessibility is off") {
                    Button("Open", action: controller.openAccessibilityAccess).buttonStyle(FlatButtonStyle())
                }
            }
            LanguagePicker(selection: $controller.settings.languageMode)
                .padding(.horizontal, 16)
            shortcut
            Hairline(inset: 0)
            recent.padding(.vertical, 8)
            Hairline(inset: 0)
            footer
        }
        .frame(width: Self.width)
        .appChrome()
        .onAppear { controller.refreshPermissions() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Mark(size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text("TinyDictate").font(.rowStrong)
                StatusLine(controller: controller)
            }
            Spacer(minLength: 8)
            Button(controller.isListening ? "Stop" : "Dictate", action: actions.toggleDictation)
                .buttonStyle(FlatButtonStyle(kind: .primary))
                .disabled(!controller.isListening && (!controller.isModelReady || controller.isTranscribing))
        }
    }

    private var shortcut: some View {
        HStack(spacing: 10) {
            Keycap(hotkey: controller.settings.hotkey)
            Text(controller.settings.hotkey.spokenName)
            Text(controller.settings.triggerMode.title).foregroundStyle(TD.ink2)
            Spacer(minLength: 0)
            IconButton(symbol: "gearshape", label: "Change key and mode") { actions.openSettings(.general) }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(height: 52)
    }

    @ViewBuilder private var recent: some View {
        if controller.history.isEmpty {
            Text(controller.settings.saveHistory ? "Your latest transcripts appear here" : "Saving history is off")
                .foregroundStyle(TD.ink2)
                .frame(maxWidth: .infinity)
                .frame(height: 64)
        } else {
            VStack(spacing: 0) {
                ForEach(controller.history.prefix(4)) { entry in
                    RecentRow(entry: entry) { controller.copyTranscript(entry) }
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            FooterButton(title: "Settings", hint: "⌘,") { actions.openSettings(nil) }
                .keyboardShortcut(",", modifiers: .command)
            FooterButton(title: "Dictionary") { actions.openSettings(.dictionary) }
            Spacer(minLength: 0)
            FooterButton(title: "Quit", hint: "⌘Q", action: actions.quit)
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(8)
    }
}

// MARK: - Parts

struct StatusLine: View {
    @ObservedObject var controller: DictationController

    private var status: (text: String, color: Color) {
        switch controller.state {
        case .listening: return ("Listening", TD.bad)
        case .transcribing: return ("Transcribing", TD.warn)
        default: break
        }
        if controller.modelLoadError != nil { return ("Models failed to load", TD.warn) }
        if !controller.isModelReady { return ("Loading models", TD.warn) }
        if !controller.isMicGranted || !controller.isAccessibilityGranted { return ("Access needed", TD.warn) }
        return ("Ready", TD.good)
    }

    var body: some View {
        HStack(spacing: 6) {
            StatusDot(color: status.color)
            Text(status.text).font(.note).foregroundStyle(TD.ink2)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .help(controller.modelLoadError ?? status.text)
    }
}

extension DictationController {
    /// The system prompt appears only once; after that, only System Settings can grant access.
    func openMicrophoneAccess() { requestMicrophonePermission(); openMicrophoneSettings() }
    func openAccessibilityAccess() { requestAccessibilityPermission(); openAccessibilitySettings() }
}

extension TranscriptEntry {
    /// App, age and speed. Isolated, so it reads left to right beside Persian text too.
    @MainActor func caption(speed: Bool) -> String {
        let parts = [appName, TDFormat.ago(timestamp)] + (speed ? [TDFormat.milliseconds(transcribeMs)] : [])
        return "\u{200E}" + parts.filter { !$0.isEmpty }.map { "\u{2068}\($0)\u{2069}" }.joined(separator: " · ")
    }
}

/// The whole row copies; the icon confirms it.
private struct RecentRow: View {
    let entry: TranscriptEntry
    let copy: () -> Void
    @ViewState private var hovering = false
    @ViewState private var copied = false
    @ViewState private var reset: Task<Void, Never>?

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(directed(entry.text.replacingOccurrences(of: "\n", with: " "))).lineLimit(1)
                    Text(copied ? "Copied" : entry.caption(speed: false)).font(.note).foregroundStyle(TD.ink2).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Persian entries start at the right edge, English ones at the left.
                .naturalDirection(for: entry.text)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 13))
                    .foregroundStyle(copied ? TD.good : hovering ? TD.ink : TD.ink2)
                    .frame(width: 16)
            }
            .padding(.horizontal, 8)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: TD.controlRadius, style: .continuous).fill(hovering ? TD.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(TD.quick, value: hovering)
        .help(entry.text)
        .accessibilityHint("Copy")
    }

    private func tap() {
        copy()
        copied = true
        reset?.cancel()
        reset = Task {
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { copied = false }
        }
    }
}

private struct FooterButton: View {
    let title: String
    var hint: String?
    let action: () -> Void
    @ViewState private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                if let hint { Text(hint).foregroundStyle(TD.ink2) }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(RoundedRectangle(cornerRadius: TD.controlRadius, style: .continuous).fill(hovering ? TD.fill : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(TD.quick, value: hovering)
    }
}
