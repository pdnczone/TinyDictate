import AppKit
import Combine

@MainActor final class DictationController: ObservableObject {
    @Published private(set) var state: DictationState = .idle {
        didSet { hudPresenter?.update(state: state, settings: settings) }
    }
    @Published var settings: DictationSettings {
        didSet {
            guard oldValue != settings else { return }
            if settings.beamWidth != 1 { settings.beamWidth = 4 }
            settings.threadCount = max(1, min(settings.threadCount, ProcessInfo.processInfo.activeProcessorCount))
            save(settings, to: "settings.json")
            if oldValue.customWords != settings.customWords { syncDictionary() }
            if oldValue.selectedMicUID != settings.selectedMicUID && isTestingMic {
                stopMicTest()
                startMicTest()
            }
            if oldValue.hotkey != settings.hotkey || oldValue.mouseButton != settings.mouseButton || oldValue.triggerMode != settings.triggerMode {
                if isListening { cancelDictation() }
                configureHotkey()
            }
            if oldValue.threadCount != settings.threadCount || oldValue.beamWidth != settings.beamWidth {
                reloadModelsIfIdle()
            }
            hudPresenter?.update(state: state, settings: settings)
        }
    }
    @Published private(set) var history: [TranscriptEntry]
    @Published private(set) var modelFiles: [ModelFileStatus] = []
    @Published private(set) var inputDevices: [AudioInputDevice] = []
    @Published private(set) var isMicGranted = false
    @Published private(set) var isAccessibilityGranted = false
    @Published private(set) var isModelReady = false
    @Published private(set) var modelLoadError: String?
    @Published private(set) var persistenceError: String?
    @Published private(set) var isTestingMic = false
    @Published private(set) var micTestLevel: Float = 0
    @Published private(set) var isCapturingMouseButton = false
    @Published var launchAtLogin = LaunchAtLoginManager.isEnabled {
        didSet {
            guard launchAtLogin != oldValue else { return }
            do { try LaunchAtLoginManager.setEnabled(launchAtLogin) }
            catch { launchAtLogin = oldValue; persistenceError = error.localizedDescription }
        }
    }
    weak var hudPresenter: HUDPresenting? {
        didSet { hudPresenter?.update(state: state, settings: settings) }
    }

    var stats: DictationStats {
        let seconds = history.reduce(0) { $0 + $1.audioDurationSec }
        let milliseconds = history.reduce(0.0) { $0 + Double($1.transcribeMs) }
        return DictationStats(totalSessions: history.count, totalWords: history.reduce(0) { $0 + $1.wordCount },
                              totalAudioSeconds: seconds, averageRealtimeFactor: seconds > 0 ? milliseconds / 1000 / seconds : 0)
    }
    var isListening: Bool { if case .listening = state { return true }; return false }
    var isTranscribing: Bool { state == .transcribing }
    let supportDir: URL
    var modelsURL: URL { TinyASREngine.resolveModelsDirectory(supportDir: supportDir) }
    var dictionaryURL: URL { supportDir.appendingPathComponent("dictionary.txt") }
    private let engine: TinyASREngine
    private let recorder = AudioRecorder()
    private let monitor = HotkeyMonitor()
    private var running = false
    private var permissionTask, meterTask, dismissTask: Task<Void, Never>?
    private var generation = UUID()
    private var loadID = UUID()
    private var activeSettings = DictationSettings()
    private var startedAt: TimeInterval = 0
    private var targetName = ""
    private var targetPID: pid_t?
    private var liveText = ""
    private var handsFree = false
    private var pendingReload = false

    init(supportDir: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/TinyDictate")) {
        self.supportDir = supportDir
        engine = TinyASREngine(supportDir: supportDir)
        let file = supportDir.appendingPathComponent("settings.json")
        let firstLaunch = !FileManager.default.fileExists(atPath: file.path)
        var initial = DictationSettings()
        var problem: String?
        do {
            try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
            if firstLaunch {
                let defaults = UserDefaults.standard
                if let language = defaults.string(forKey: "languageMode").flatMap(DictationLanguageMode.init(rawValue:)) {
                    initial.languageMode = language
                }
                let keys: [String: HoldHotkey] = ["left_control": .leftControl, "right_control": .rightControl,
                                                 "right_option": .rightOption, "fn": .fnKey]
                if let key = keys[defaults.string(forKey: "hotkey") ?? ""] { initial.hotkey = key }
                if defaults.object(forKey: "soundEnabled") != nil && !defaults.bool(forKey: "soundEnabled") {
                    initial.startSound = .none
                    initial.stopSound = .none
                }
                let legacy = supportDir.appendingPathComponent("dictionary.txt")
                if FileManager.default.fileExists(atPath: legacy.path) {
                    let content = try String(contentsOf: legacy, encoding: .utf8)
                    for line in content.split(whereSeparator: \.isNewline) {
                        let fields = line.components(separatedBy: "=>").map { $0.trimmingCharacters(in: .whitespaces) }
                        guard let term = fields.first, !term.isEmpty, !term.hasPrefix("#"),
                              !initial.customWords.contains(where: { $0.term == term }) else { continue }
                        initial.customWords.append(.init(term: term, replacement: fields.dropFirst().joined(separator: "=>")))
                    }
                }
            } else {
                initial = try JSONDecoder().decode(DictationSettings.self, from: Data(contentsOf: file))
            }
        } catch { problem = error.localizedDescription }
        initial.beamWidth = initial.beamWidth == 1 ? 1 : 4
        initial.threadCount = min(max(1, initial.threadCount), ProcessInfo.processInfo.activeProcessorCount)
        settings = initial
        var entries = [TranscriptEntry]()
        let saved = supportDir.appendingPathComponent("history.json")
        if FileManager.default.fileExists(atPath: saved.path) {
            do { entries = try JSONDecoder().decode([TranscriptEntry].self, from: Data(contentsOf: saved)) }
            catch { problem = error.localizedDescription }
        }
        history = Array(entries.prefix(200))
        persistenceError = problem
        if firstLaunch && problem == nil {
            save(initial, to: "settings.json")
            if !FileManager.default.fileExists(atPath: dictionaryURL.path) { syncDictionary() }
        }
        refreshModelFiles()
        refreshInputDevices()
        refreshPermissions()
    }

    private func save<T: Encodable>(_ value: T, to name: String) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(value).write(to: supportDir.appendingPathComponent(name), options: .atomic)
        } catch { persistenceError = error.localizedDescription }
    }

    private func syncDictionary() {
        let lines = settings.customWords.map { $0.term + ($0.replacement.isEmpty ? "" : " => " + $0.replacement) }
        do { try lines.joined(separator: "\n").write(to: dictionaryURL, atomically: true, encoding: .utf8) }
        catch { persistenceError = error.localizedDescription }
    }

    func start() {
        guard !running else { return }
        running = true
        monitor.onStart = { [weak self] locked in self?.startDictation(handsFree: locked) }
        monitor.onStop = { [weak self] in self?.stopDictation() }
        monitor.onCancel = { [weak self] in self?.cancelDictation() }
        monitor.onCapturedMouseButton = { [weak self] button in
            guard let self else { return }
            self.isCapturingMouseButton = false
            self.settings.mouseButton = button
        }
        configureHotkey()
        refreshPermissions()
        reloadModels()
    }
    func stop() {
        running = false
        monitor.stop()
        permissionTask?.cancel()
        permissionTask = nil
        stopMicTest()
        cancelDictation()
        dismissTask?.cancel()
        state = .idle
    }

    private func configureHotkey() {
        monitor.hotkey = settings.hotkey
        monitor.mouseButton = settings.mouseButton
        monitor.triggerMode = settings.triggerMode
        if running { monitor.start() }
    }

    func toggleMouseButtonCapture() {
        if isCapturingMouseButton {
            cancelMouseButtonCapture()
            return
        }
        refreshPermissions()
        guard isAccessibilityGranted else {
            openAccessibilitySettings()
            return
        }
        isCapturingMouseButton = true
        monitor.isCapturingMouseButton = true
    }

    func cancelMouseButtonCapture() {
        isCapturingMouseButton = false
        monitor.isCapturingMouseButton = false
    }

    func refreshPermissions() {
        let trusted = PermissionsManager.isAccessibilityGranted
        if running && trusted && !isAccessibilityGranted { monitor.reinstall() }
        isAccessibilityGranted = trusted
        isMicGranted = PermissionsManager.isMicGranted
        if isMicGranted && trusted {
            permissionTask?.cancel()
            permissionTask = nil
        } else if running && permissionTask == nil {
            permissionTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    guard let self else { return }
                    self.refreshPermissions()
                }
            }
        }
    }
    func requestMicrophonePermission() {
        Task { [weak self] in
            await PermissionsManager.requestMicrophone()
            self?.refreshPermissions()
        }
    }
    func requestAccessibilityPermission() { PermissionsManager.requestAccessibility(); refreshPermissions() }
    func openMicrophoneSettings() { PermissionsManager.openMicrophoneSettings() }
    func openAccessibilitySettings() { PermissionsManager.openAccessibilitySettings() }
    func setLaunchAtLogin(_ enabled: Bool) { launchAtLogin = enabled }
    func refreshInputDevices() { inputDevices = AudioInputDevice.listAvailableDevices() }
    func refreshModelFiles() { modelFiles = engine.inspectModelFiles() }
    func openModelsFolder() { NSWorkspace.shared.open(modelsURL) }
    func showHUDPreview() { hudPresenter?.showPreviewSample(settings: settings) }
    func previewSound(_ option: SoundOption, starting: Bool) {
        PasteManager.playSound(option, starting: starting, volume: settings.soundVolume)
    }

    func reloadModels() { reloadModelsIfIdle(force: true) }
    private func reloadModelsIfIdle(force: Bool = false) {
        guard running else { return }
        guard !isListening && !isTranscribing else { pendingReload = true; return }
        pendingReload = false
        refreshModelFiles()
        isModelReady = false
        modelLoadError = nil
        let id = UUID()
        loadID = id
        Task { [weak self, engine, settings] in
            do {
                try await engine.preload(threadCount: settings.threadCount, beamWidth: settings.beamWidth, reload: force)
                if self?.loadID == id { self?.isModelReady = true }
            } catch {
                if self?.loadID == id { self?.modelLoadError = error.localizedDescription }
            }
        }
    }

    func startMicTest() {
        guard !isTestingMic, !isListening, !isTranscribing else { return }
        refreshPermissions()
        guard isMicGranted else { requestMicrophonePermission(); return }
        do {
            try recorder.startMicTest(selectedMicUID: settings.selectedMicUID)
            isTestingMic = true
            startMeter()
        } catch { present(.error(error.localizedDescription)) }
    }
    func stopMicTest() {
        guard isTestingMic else { return }
        meterTask?.cancel()
        recorder.stopMicTest()
        isTestingMic = false
        micTestLevel = 0
    }
    private func startMeter() {
        meterTask?.cancel()
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard let self else { return }
                if self.isTestingMic { self.micTestLevel = self.recorder.level }
                else if self.isListening {
                    self.state = .listening(level: self.recorder.level, bands: self.recorder.bands, liveText: self.liveText,
                                            elapsed: ProcessInfo.processInfo.systemUptime - self.startedAt, handsFree: self.handsFree)
                } else { return }
            }
        }
    }

    func toggleDictation() {
        if isListening { stopDictation() } else { startDictation(handsFree: true) }
    }
    func startDictation(handsFree: Bool = true) {
        guard !isListening else { return }
        guard !isTranscribing else { monitor.reset(); return }
        refreshPermissions()
        guard isMicGranted, isModelReady else {
            monitor.reset()
            present(.error(!isMicGranted ? "Microphone permission required." : modelLoadError ?? "Models are loading."))
            if !isMicGranted { requestMicrophonePermission() }
            return
        }
        stopMicTest()
        dismissTask?.cancel()
        activeSettings = settings
        targetName = PasteManager.frontmostAppName
        targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let id = UUID()
        generation = id
        liveText = ""
        self.handsFree = handsFree
        if handsFree { monitor.reset(handsFree: true) }
        if settings.liveStreamingPreview {
            engine.startStreamingSession(mode: settings.languageMode, customWords: settings.customWords)
            let update: @MainActor @Sendable (String) -> Void = { [weak self] text in
                guard let self, self.generation == id, self.isListening else { return }
                self.liveText = text
            }
            recorder.onChunk = { [engine] in engine.pushStreamingAudio($0, onPartial: update) }
        } else {
            engine.warm(mode: activeSettings.languageMode)
        }
        do {
            try recorder.start(selectedMicUID: settings.selectedMicUID)
            startedAt = ProcessInfo.processInfo.systemUptime
            state = .listening(level: 0, bands: recorder.bands, liveText: "", elapsed: 0, handsFree: handsFree)
            startMeter()
            PasteManager.playSound(settings.startSound, starting: true, volume: settings.soundVolume)
        } catch {
            monitor.reset()
            _ = finishCapture()
            present(.error(error.localizedDescription))
        }
    }
    private func finishCapture() -> [Float] {
        meterTask?.cancel()
        let audio = recorder.stop()
        recorder.onChunk = nil
        engine.endStreamingSession()
        return audio
    }
    func cancelDictation() {
        guard isListening || isTranscribing else { return }
        generation = UUID()
        monitor.reset()
        if isListening { _ = finishCapture() }
        state = .idle
        if pendingReload { reloadModels() }
    }
    func stopDictation() {
        guard isListening else { return }
        monitor.reset()
        let audio = finishCapture()
        state = .transcribing
        PasteManager.playSound(activeSettings.stopSound, starting: false, volume: activeSettings.soundVolume)
        guard !audio.isEmpty else { present(.error("No microphone audio received.")); return }
        let id = generation
        Task { [weak self, engine, activeSettings] in
            do {
                let result = try await engine.transcribe(samples: audio, mode: activeSettings.languageMode,
                    beamWidth: activeSettings.beamWidth, customWords: activeSettings.customWords,
                    persianCleanup: activeSettings.persianCleanup)
                guard let self, self.generation == id else { return }
                self.complete(result, seconds: Double(audio.count) / 16000)
            } catch {
                if self?.generation == id { self?.present(.error(error.localizedDescription)) }
            }
        }
    }

    private func complete(_ result: TinyASREngine.Transcript, seconds: Double) {
        guard !result.text.isEmpty else { present(.error("No speech detected.")); return }
        if settings.saveHistory && activeSettings.saveHistory {
            let entry = TranscriptEntry(text: result.text, language: result.detectedLang, audioDurationSec: seconds,
                transcribeMs: result.transcribeMs, wordCount: result.text.split(whereSeparator: \.isWhitespace).count,
                appName: targetName)
            history = [entry] + history.prefix(199)
            save(history, to: "history.json")
        }
        let changed = targetPID != NSWorkspace.shared.frontmostApplication?.processIdentifier
        let mode = changed ? PasteMode.copyOnly : activeSettings.pasteMode
        let delivered = PasteManager.paste(result.text, mode: mode)
        if !delivered || (changed && activeSettings.pasteMode != .copyOnly) {
            present(.error("Automatic paste unavailable. Check the clipboard."))
        } else {
            present(.done(text: result.text, transcribeMs: result.transcribeMs))
        }
    }

    private func present(_ next: DictationState) {
        dismissTask?.cancel()
        state = next
        if pendingReload { reloadModels() }
        let delay: Int = if case .error = next { 4 } else { 2 }
        dismissTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.state = .idle
        }
    }
    func copyTranscript(_ entry: TranscriptEntry) { PasteManager.paste(entry.text, mode: .copyOnly) }
    func deleteTranscript(_ entry: TranscriptEntry) {
        history.removeAll { $0.id == entry.id }
        save(history, to: "history.json")
    }
    func clearHistory() { history = []; save(history, to: "history.json") }
    func addCustomWord(term: String, replacement: String = "") {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        settings.customWords.append(.init(term: trimmed, replacement: replacement))
    }
    func removeCustomWord(_ entry: CustomWordEntry) { settings.customWords.removeAll { $0.id == entry.id } }
    func resetSettings() { settings = DictationSettings() }
}
