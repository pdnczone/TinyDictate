import SwiftUI

// MARK: - General

struct GeneralPane: View {
    @ObservedObject var controller: DictationController

    var body: some View {
        PaneScroll {
            if !controller.isMicGranted || !controller.isAccessibilityGranted || controller.persistenceError != nil {
                attention
            }
            SettingsGroup("Dictation key", note: controller.settings.hotkey == .fnKey
                ? "If fn opens the emoji picker, set “Press 🌐 key to” to “Do Nothing” in Keyboard settings" : nil) {
                KeyboardGraphic(selection: $controller.settings.hotkey)
                Hairline(inset: 0)
                SettingsRow(
                    title: "Mouse button",
                    detail: controller.isCapturingMouseButton
                        ? "Click any side or middle button on your mouse now…"
                        : "Optional trigger alongside keyboard — blocks Back/Forward while dictating"
                ) {
                    HStack(spacing: 6) {
                        PopUp(
                            label: "Mouse button",
                            options: mouseButtonOptions,
                            selection: Binding(
                                get: { controller.settings.mouseButton ?? -1 },
                                set: { controller.settings.mouseButton = $0 < 0 ? nil : $0 }
                            )
                        )
                        .frame(width: 178)
                        Button(controller.isCapturingMouseButton ? "Cancel" : "Detect") {
                            controller.toggleMouseButtonCapture()
                        }
                        .buttonStyle(FlatButtonStyle())
                        .foregroundStyle(controller.isCapturingMouseButton ? TD.accent : Color.primary)
                    }
                }
                Hairline()
                SettingsRow(title: "Mode", detail: controller.settings.triggerMode.instruction(for: controller.settings.hotkey)) {
                    Segmented(label: "Mode", options: TriggerMode.displayOrder.map { ($0, $0.title) },
                              selection: $controller.settings.triggerMode)
                        .frame(width: 280)
                }
                GestureGraphic(mode: controller.settings.triggerMode)
                    .padding(.top, 4)
                    .padding(.bottom, TD.gutter)
            }
            .onDisappear { controller.cancelMouseButtonCapture() }
            SettingsGroup("Language and output") {
                SettingsRow(title: "Spoken language") {
                    LanguagePicker(selection: $controller.settings.languageMode).frame(width: 280)
                }
                ForEach(PasteMode.allCases) { mode in
                    Hairline()
                    ChoiceRow(title: mode.displayName, detail: mode.detail, selected: controller.settings.pasteMode == mode) {
                        controller.settings.pasteMode = mode
                    }
                }
            }
            SettingsGroup {
                SwitchRow(title: "Open at login", isOn: $controller.launchAtLogin)
                Hairline()
                SwitchRow(title: "Save history", detail: "The last 200 transcripts, on this Mac only", isOn: $controller.settings.saveHistory)
                Hairline()
                SwitchRow(title: "Tidy Persian text", detail: "Unifies letter forms and fixes spacing", isOn: $controller.settings.persianCleanup)
            }
        }
    }

    private var mouseButtonOptions: [(value: Int, title: String)] {
        var list = MouseButtonName.presets.map { (value: $0.value ?? -1, title: $0.title) }
        if let current = controller.settings.mouseButton, !list.contains(where: { $0.value == current }) {
            list.append((value: current, title: MouseButtonName.title(for: current)))
        }
        return list
    }

    private var attention: some View {
        SettingsGroup {
            if !controller.isMicGranted {
                AttentionRow(title: "Allow microphone access", detail: "TinyDictate cannot hear you without it") {
                    Button("Open Settings", action: controller.openMicrophoneAccess).buttonStyle(FlatButtonStyle())
                }
            }
            if !controller.isMicGranted && !controller.isAccessibilityGranted { Hairline() }
            if !controller.isAccessibilityGranted {
                AttentionRow(title: "Allow Accessibility access", detail: "Needed to notice the key and paste into other apps") {
                    Button("Open Settings", action: controller.openAccessibilityAccess).buttonStyle(FlatButtonStyle())
                }
            }
            if let problem = controller.persistenceError {
                if !controller.isMicGranted || !controller.isAccessibilityGranted { Hairline() }
                AttentionRow(title: "Settings could not be saved", detail: problem) { EmptyView() }
            }
        }
    }
}

/// One of several exclusive options, explained.
private struct ChoiceRow: View {
    let title: String
    let detail: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                RowLabel(title: title, detail: detail)
                Spacer(minLength: 0)
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TD.accent)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, TD.gutter)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Audio

struct AudioPane: View {
    @ObservedObject var controller: DictationController
    @ViewState private var volume = 0.45

    private var devices: [(value: String, title: String)] {
        var list = controller.inputDevices.map { (value: $0.uid, title: $0.name) }
        let current = controller.settings.selectedMicUID
        if !list.contains(where: { $0.value == current }) { list.append((current, "Previous microphone (not connected)")) }
        return list
    }

    var body: some View {
        PaneScroll {
            SettingsGroup("Microphone", note: "The test measures sound and records nothing") {
                MicrophoneGraphic(controller: controller)
                Hairline(inset: 0)
                SettingsRow(title: "Input device") {
                    HStack(spacing: 4) {
                        PopUp(label: "Input device", options: devices, selection: $controller.settings.selectedMicUID).frame(width: 240)
                        IconButton(symbol: "arrow.clockwise", label: "Refresh the list", action: controller.refreshInputDevices)
                    }
                }
                Hairline()
                SwitchRow(title: "Test microphone", isOn: Binding(
                    get: { controller.isTestingMic },
                    set: { $0 ? controller.startMicTest() : controller.stopMicTest() }))
                    .disabled(controller.isListening || controller.isTranscribing)
            }
            SettingsGroup("Start and stop sounds") {
                HStack(spacing: 16) {
                    soundCard("Start", \.startSound, starting: true)
                    soundCard("Stop", \.stopSound, starting: false)
                }
                .padding(TD.gutter)
                Hairline()
                SettingsRow(title: "Volume") {
                    HStack(spacing: 12) {
                        // Commit on release: every settings change is written to disk.
                        Slider(value: $volume, in: 0...1) { editing in
                            guard !editing else { return }
                            controller.settings.soundVolume = volume
                            controller.previewSound(controller.settings.startSound, starting: true)
                        }
                        .controlSize(.small)
                        .frame(width: 220)
                        .accessibilityLabel("Volume")
                        Text(verbatim: "\(Int((volume * 100).rounded()))%").foregroundStyle(TD.ink2).frame(width: 40, alignment: .trailing)
                    }
                }
            }
        }
        .onAppear { volume = controller.settings.soundVolume }
        .onChange(of: controller.settings.soundVolume) { volume = $0 }
        .onDisappear { controller.stopMicTest() }
    }

    private func soundCard(_ title: String, _ path: WritableKeyPath<DictationSettings, SoundOption>, starting: Bool) -> some View {
        SoundCard(title: title, starting: starting,
                  // Choosing a sound plays it.
                  option: Binding(get: { controller.settings[keyPath: path] }, set: {
                      controller.settings[keyPath: path] = $0
                      controller.previewSound($0, starting: starting)
                  }),
                  muted: controller.settings.soundVolume < 0.01) {
            controller.previewSound(controller.settings[keyPath: path], starting: starting)
        }
    }
}

// MARK: - Widget

struct HUDPane: View {
    @ObservedObject var controller: DictationController
    private var hidden: Bool { controller.settings.hudPosition == .hidden }

    var body: some View {
        PaneScroll {
            SettingsGroup("Position") {
                HStack(spacing: 16) {
                    ForEach(HUDPosition.displayOrder) { position in
                        let selected = controller.settings.hudPosition == position
                        Button { controller.settings.hudPosition = position } label: {
                            VStack(spacing: 10) {
                                MacBookGraphic(position: position, selected: selected)
                                Text(position.displayName).font(selected ? .rowStrong : .row).foregroundStyle(selected ? TD.ink : TD.ink2)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(TD.gutter)
            }
            SettingsGroup("Appearance") {
                WidgetStage(controller: controller)
                Hairline(inset: 0)
                SettingsRow(title: "Style") {
                    Segmented(label: "Style", options: [(HUDStyle.compact, "Compact"), (.expanded, "Expanded with live text")],
                              selection: Binding(get: { controller.settings.hudStyle }, set: { style in
                                  var next = controller.settings
                                  next.hudStyle = style
                                  // The segment promises live text, so choosing it turns live text on.
                                  if style == .expanded { next.liveStreamingPreview = true }
                                  controller.settings = next
                              }))
                        .frame(width: 356)
                }
                .disabled(hidden)
                Hairline()
                SwitchRow(title: "Live text", detail: controller.settings.hudStyle == .compact
                          ? "Shown in the expanded style" : "Words appear under the wave as you say them",
                          isOn: $controller.settings.liveStreamingPreview)
                    .disabled(hidden || controller.settings.hudStyle == .compact)
                Hairline()
                SettingsRow(title: "Preview", detail: "Plays a sample dictation where the widget opens") {
                    Button("Show Preview", action: controller.showHUDPreview).buttonStyle(FlatButtonStyle(kind: .primary))
                }
                .disabled(hidden)
            }
        }
    }
}
