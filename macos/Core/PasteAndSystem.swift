import AppKit
import AVFoundation
import ApplicationServices

@MainActor enum PasteManager {
    static var frontmostAppName: String {
        NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
    }

    private static func appendPasteLog(_ line: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TinyDictate", isDirectory: true)
        let url = dir.appendingPathComponent("paste.log")
        let entry = "[\(ISO8601DateFormatter().string(from: Date()))] \(line)\n"
        if let data = entry.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: url.path),
               let fh = try? FileHandle(forWritingTo: url) {
                _ = try? fh.seekToEnd()
                try? fh.write(contentsOf: data)
                try? fh.close()
            } else {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    @discardableResult static func paste(_ text: String, mode: PasteMode) -> Bool {
        guard !text.isEmpty else { return false }
        let board = NSPasteboard.general
        let axTrusted = AXIsProcessTrusted()
        let postAllowed = CGPreflightPostEventAccess()
        let canPost = axTrusted && postAllowed
        let restore = mode == .pasteAndRestoreClipboard && canPost

        let previous: [NSPasteboardItem] = restore ? (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        } : []

        board.clearContents()
        guard board.setString(text, forType: .string) else {
            appendPasteLog("pasteboard.setString FAILED mode=\(mode.rawValue)")
            if !previous.isEmpty { board.writeObjects(previous) }
            return false
        }

        appendPasteLog("mode=\(mode.rawValue) ax=\(axTrusted) post=\(postAllowed) front=\(frontmostAppName)")

        guard mode != .copyOnly else { return true }
        if !postAllowed { _ = CGRequestPostEventAccess() }
        guard canPost else { return false }

        let count = board.changeCount

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let source = CGEventSource(stateID: .combinedSessionState)
            let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: 55, keyDown: true)
            let vDown = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)
            let vUp = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
            let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: 55, keyDown: false)

            cmdDown?.flags = .maskCommand
            vDown?.flags = .maskCommand
            vUp?.flags = .maskCommand
            cmdUp?.flags = []

            cmdDown?.post(tap: .cgSessionEventTap)
            vDown?.post(tap: .cgSessionEventTap)

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.018) {
                vUp?.post(tap: .cgSessionEventTap)
                cmdUp?.post(tap: .cgSessionEventTap)
            }

            if restore {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.70) {
                    guard board.changeCount == count else { return }
                    board.clearContents()
                    if !previous.isEmpty { board.writeObjects(previous) }
                }
            }
        }
        return true
    }

    private static var activePlayer: AVAudioPlayer?

    static func playSound(_ option: SoundOption, starting: Bool, volume: Double = 0.45) {
        let clampedVol = Float(max(0.0, min(1.0, volume)))
        guard option != .none, clampedVol > 0.001 else { return }

        if let sysName = option.systemSoundName {
            if let sound = NSSound(named: NSSound.Name(sysName)) {
                sound.volume = clampedVol
                sound.play()
            }
            return
        }

        let wavData: Data
        switch option {
        case .softChime:
            wavData = synthesizeChime(freqs: starting ? [523.25, 659.25] : [659.25, 523.25], noteMs: 65, overlapMs: 22)
        case .softTap:
            wavData = synthesizeTap(freq: starting ? 440.0 : 340.0, durationMs: 42)
        default:
            return
        }

        if let player = try? AVAudioPlayer(data: wavData) {
            player.volume = clampedVol
            player.prepareToPlay()
            player.play()
            activePlayer = player
        }
    }

    private static func synthesizeChime(freqs: [Double], noteMs: Double, overlapMs: Double) -> Data {
        let sr = 44_100.0
        let noteSamples = Int(sr * noteMs / 1000.0)
        let stepSamples = max(1, Int(sr * (noteMs - overlapMs) / 1000.0))
        let tailSamples = Int(sr * 0.07)
        let total = stepSamples * max(0, freqs.count - 1) + noteSamples + tailSamples
        var buf = [Double](repeating: 0, count: total)

        for (idx, freq) in freqs.enumerated() {
            let offset = idx * stepSamples
            let len = noteSamples + tailSamples
            for i in 0..<len where offset + i < total {
                let t = Double(i) / sr
                let attack = min(1.0, t / 0.006)
                let decay = exp(-t * 16.0)
                let sample = (sin(2.0 * .pi * freq * t) * 0.78 + sin(2.0 * .pi * freq * 2.0 * t) * 0.14) * attack * decay
                buf[offset + i] += sample * 0.55
            }
        }
        return encodePCM16Wav(samples: buf, sampleRate: Int(sr))
    }

    private static func synthesizeTap(freq: Double, durationMs: Double) -> Data {
        let sr = 44_100.0
        let total = Int(sr * durationMs / 1000.0)
        var buf = [Double](repeating: 0, count: total)
        for i in 0..<total {
            let t = Double(i) / sr
            let attack = min(1.0, t / 0.002)
            let decay = exp(-t * 65.0)
            buf[i] = sin(2.0 * .pi * freq * t) * attack * decay * 0.6
        }
        return encodePCM16Wav(samples: buf, sampleRate: Int(sr))
    }

    private static func encodePCM16Wav(samples: [Double], sampleRate: Int) -> Data {
        var data = Data()
        let byteCount = UInt32(samples.count * 2)
        func appendLE<T: FixedWidthInteger>(_ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36) + byteCount)
        data.append(contentsOf: "WAVEfmt ".utf8)
        appendLE(UInt32(16))
        appendLE(UInt16(1))
        appendLE(UInt16(1))
        appendLE(UInt32(sampleRate))
        appendLE(UInt32(sampleRate * 2))
        appendLE(UInt16(2))
        appendLE(UInt16(16))
        data.append(contentsOf: "data".utf8)
        appendLE(byteCount)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            appendLE(Int16(clamped * 32767.0))
        }
        return data
    }
}

@MainActor enum PermissionsManager {
    static var isMicGranted: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }
    static var isAccessibilityGranted: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }
    static func requestMicrophone() async {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
        } else if !isMicGranted { openMicrophoneSettings() }
    }
    static func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
    static func openAccessibilitySettings() { open("Privacy_Accessibility") }
    static func openMicrophoneSettings() { open("Privacy_Microphone") }
    private static func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
}

enum LaunchAtLoginManager {
    private static let label = "com.pdnc.tinydictate"
    private static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/" + label + ".plist")
    }
    static var isEnabled: Bool { FileManager.default.fileExists(atPath: url.path) }
    static func setEnabled(_ enabled: Bool) throws {
        if !enabled {
            if isEnabled { try FileManager.default.removeItem(at: url) }
            return
        }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/Applications/TinyDictate.app/Contents/MacOS/TinyDictate"],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua"
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
