import AVFoundation
import SwiftUI

// Flat illustrations for Settings. Each one shows real state: the chosen key, the gesture, the live
// microphone, the actual shape of a sound file, where the widget opens, what is stored on disk.

// MARK: - Keyboard

/// The bottom of a Mac keyboard, cropped by the card the way Apple crops hardware in Settings.
/// Keys that can start a dictation are lit; the rest are outlines that place them.
struct KeyboardGraphic: View {
    @Binding var selection: HoldHotkey
    private static let gap: CGFloat = 5
    private static let height: CGFloat = 50

    var body: some View {
        VStack(spacing: Self.gap) {
            // Shift row, seen from its lower half.
            HStack(spacing: Self.gap) {
                blank.frame(width: 84)
                ForEach(0..<10, id: \.self) { _ in blank }
                blank.frame(width: 84)
            }
            .frame(height: Self.height)
            .padding(.top, -Self.height / 2)
            HStack(spacing: Self.gap) {
                key(.fnKey, 46)
                key(.leftControl, 54)
                key(.leftOption, 54)
                blank.overlay { legend("⌘", "command").foregroundStyle(TD.ink2.opacity(0.6)) }.frame(width: 62)
                blank
                key(.rightCommand, 62)
                key(.rightOption, 54)
                key(.rightControl, 54)
            }
            .frame(height: Self.height)
        }
        .padding(.horizontal, TD.gutter)
        .padding(.bottom, TD.gutter)
        .background(TD.stage)
        .clipped()
    }

    private var blank: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(TD.outline, lineWidth: 1).accessibilityHidden(true)
    }

    private func key(_ key: HoldHotkey, _ width: CGFloat) -> some View {
        let selected = selection == key
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        return Button { selection = key } label: {
            legend(key.symbol, key.legend)
                .foregroundStyle(selected ? TD.onAccent : TD.ink)
                .frame(width: width, height: Self.height)
                .background(shape.fill(selected ? TD.accent : TD.key))
                .overlay(shape.strokeBorder(selected ? .clear : TD.outline, lineWidth: 1))
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .help(key.spokenName)
        .accessibilityLabel(key.spokenName)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func legend(_ symbol: String, _ name: String) -> some View {
        VStack(spacing: 5) {
            if symbol == "fn" {
                Text("fn").font(.system(size: 12, weight: .medium)).frame(height: 16)
                Image(systemName: "globe").font(.system(size: 11)).frame(height: 12)
            } else {
                Text(symbol).font(.system(size: 14, weight: .medium)).frame(height: 16)
                Text(name).font(.system(size: 10.5)).fixedSize().frame(height: 12)
            }
        }
    }
}

// MARK: - Gestures

/// Two timing diagrams: what the finger does above, when the app listens below.
struct GestureGraphic: View {
    let mode: TriggerMode

    var body: some View {
        HStack(spacing: 12) {
            panel("Hold to talk", presses: [(0.10, 0.90)], listens: (0.16, 0.90), active: mode.holds)
            panel("Double-tap for hands-free", presses: [(0.10, 0.15), (0.21, 0.26), (0.85, 0.90)], listens: (0.26, 0.90), active: mode.doubleTaps)
        }
        .padding(.horizontal, TD.gutter)
        .animation(TD.quick, value: mode)
        .accessibilityHidden(true)
    }

    private func panel(_ title: String, presses: [(Double, Double)], listens: (Double, Double), active: Bool) -> some View {
        VStack(spacing: 10) {
            Canvas { context, size in
                let key = active ? TD.ink : TD.ink2, voice = active ? TD.accent : TD.ink2
                // The key: up, down while pressed.
                var line = Path()
                let up = 6.0, down = 20.0
                line.move(to: CGPoint(x: 0, y: up))
                for press in presses {
                    line.addLine(to: CGPoint(x: size.width * press.0, y: up))
                    line.addLine(to: CGPoint(x: size.width * press.0, y: down))
                    line.addLine(to: CGPoint(x: size.width * press.1, y: down))
                    line.addLine(to: CGPoint(x: size.width * press.1, y: up))
                }
                line.addLine(to: CGPoint(x: size.width, y: up))
                context.stroke(line, with: .color(key), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                // The voice, for as long as the app listens.
                var x = 1.0
                var index = 0
                while x < size.width {
                    let heard = x >= size.width * listens.0 && x <= size.width * listens.1
                    let wave = abs(sin(Double(index) * 0.9) * 0.6 + sin(Double(index) * 0.37) * 0.5)
                    let height = heard ? 4 + 14 * min(1, wave) : 2
                    context.fill(Path(roundedRect: CGRect(x: x, y: 38 - height / 2, width: 2, height: height), cornerRadius: 1),
                                 with: .color(heard ? voice : TD.outline))
                    x += 5
                    index += 1
                }
            }
            .frame(height: 48)
            Text(title).font(.note).foregroundStyle(active ? TD.ink : TD.ink2)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(TD.stage))
        .opacity(active ? 1 : 0.45)
    }
}

// MARK: - Microphone

/// The last few seconds of the microphone, newest on the right, over a flat VU bar.
struct MicrophoneGraphic: View {
    @ObservedObject var controller: DictationController
    @ViewState private var trace = [Float](repeating: 0, count: MicrophoneMeter.columns)

    var body: some View {
        let active = controller.isTestingMic
        MicrophoneMeter(trace: trace, level: active ? controller.micTestLevel : 0)
            .onReceive(controller.$micTestLevel) { level in
                guard controller.isTestingMic else { return }
                trace.removeFirst()
                trace.append(max(0.0001, level))
            }
            .onChange(of: active) { if $0 { trace = Array(repeating: 0, count: MicrophoneMeter.columns) } }
    }
}

struct MicrophoneMeter: View {
    let trace: [Float]
    let level: Float
    static let columns = 100
    private static let ticks = 50

    /// Core reports rms × 8, so full scale is about −18 dBFS.
    static func loudness(_ level: Float) -> Double {
        min(1, max(0, (20 * log10(max(Double(level), 0.0001) / 8) + 58) / 40))
    }

    var body: some View {
        let now = level > 0 ? Self.loudness(level) : 0
        VStack(spacing: 12) {
            Canvas { context, size in
                let pitch = size.width / Double(Self.columns)
                for (index, level) in trace.enumerated() {
                    let height = max(2, size.height * Self.loudness(level))
                    let rect = CGRect(x: Double(index) * pitch + (pitch - 2) / 2, y: (size.height - height) / 2, width: 2, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(level > 0 ? TD.accent : TD.outline))
                }
            }
            .frame(height: 64)
            HStack(spacing: 3) {
                ForEach(0..<Self.ticks, id: \.self) { index in
                    let tint = index < 33 ? TD.good : index < 43 ? TD.warn : TD.bad
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Double(index) < now * Double(Self.ticks) ? tint : TD.outline)
                        .frame(height: 8)
                }
            }
        }
        .padding(TD.gutter)
        .background(TD.stage)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Input level")
        .accessibilityValue("\(Int(now * 100))%")
    }
}

// MARK: - Sounds

/// The real outline of each sound: read from the file macOS ships, or from the same tones
/// PasteManager synthesizes.
@MainActor enum SoundShape {
    static let bars = 44
    private static var cache: [String: [Double]] = [:]

    static func peaks(_ option: SoundOption, starting: Bool) -> [Double] {
        let key = option.rawValue + (starting ? "+" : "-")
        if let hit = cache[key] { return hit }
        var samples: [Float]
        switch option {
        case .none: samples = []
        case .softChime: samples = tones([(starting ? 523.25 : 659.25, 0), (starting ? 659.25 : 523.25, 0.043)], length: 0.18, decay: 16)
        case .softTap: samples = tones([(starting ? 440 : 340, 0)], length: 0.18, decay: 65)
        default: samples = option.systemSoundName.flatMap(read) ?? []
        }
        // Trailing silence would squash the part people hear.
        let ceiling = samples.map(abs).max() ?? 0
        if let end = samples.lastIndex(where: { abs($0) > ceiling * 0.03 }) { samples = Array(samples[...end]) }
        var result = [Double](repeating: 0, count: bars)
        if ceiling > 0 {
            for bar in 0..<bars {
                let range = samples.count * bar / bars..<max(samples.count * bar / bars + 1, samples.count * (bar + 1) / bars)
                result[bar] = Double(samples[range.clamped(to: 0..<samples.count)].map(abs).max() ?? 0) / Double(ceiling)
            }
        }
        cache[key] = result
        return result
    }

    private static func read(_ name: String) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData?[0] else { return nil }
        return Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
    }
    private static func tones(_ notes: [(frequency: Double, start: Double)], length: Double, decay: Double) -> [Float] {
        var samples = [Float](repeating: 0, count: Int(length * 8000))
        for note in notes {
            for index in samples.indices {
                let t = Double(index) / 8000 - note.start
                guard t >= 0 else { continue }
                let envelope = min(1, t / 0.006) * exp(-t * decay)
                samples[index] += Float(sin(2 * .pi * note.frequency * t) * envelope)
            }
        }
        return samples
    }
}

/// One sound: its waveform, a play button, and the menu that changes it.
struct SoundCard: View {
    let title: String
    let starting: Bool
    @Binding var option: SoundOption
    let muted: Bool
    let play: () -> Void
    @ViewState private var sweep: CGFloat = 1

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                bars.foregroundStyle(TD.ink2.opacity(0.5))
                    .overlay { bars.foregroundStyle(TD.accent).mask(alignment: .leading) {
                        GeometryReader { Rectangle().frame(width: $0.size.width * sweep) }
                    } }
                    .onChange(of: option) { _ in animate() }
                Button { play(); animate() } label: {
                    Image(systemName: "play.fill").font(.system(size: 12)).foregroundStyle(TD.ink)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(TD.card))
                        .overlay(Circle().strokeBorder(TD.outline, lineWidth: 1))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(option == .none || muted)
                .opacity(option == .none || muted ? 0.4 : 1)
                .help("Play \(title.lowercased()) sound")
                .accessibilityLabel("Play \(title.lowercased()) sound")
            }
            .padding(.horizontal, 12)
            .frame(height: 72)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(TD.stage))
            HStack(spacing: 12) {
                Text(title)
                PopUp(label: "\(title) sound", options: SoundOption.allCases.map { ($0, $0.title) }, selection: $option)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The accent runs through the outline as the sound plays.
    private func animate() {
        guard option != .none, !muted else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { sweep = 0 }
        withAnimation(.linear(duration: 0.6)) { sweep = 1 }
    }

    private var bars: some View {
        let peaks = SoundShape.peaks(option, starting: starting)
        return GeometryReader { proxy in
            let pitch = proxy.size.width / CGFloat(peaks.count)
            Path { path in
                for (index, peak) in peaks.enumerated() {
                    let height = 2 + (proxy.size.height - 2) * peak
                    path.addRoundedRect(in: CGRect(x: CGFloat(index) * pitch, y: (proxy.size.height - height) / 2, width: 2, height: height),
                                        cornerSize: CGSize(width: 1, height: 1))
                }
            }
        }
        .frame(height: 44)
        .accessibilityHidden(true)
    }
}

// MARK: - Widget position

/// A MacBook in outline: notch, menu bar, and one solid pill where the widget opens.
struct MacBookGraphic: View {
    let position: HUDPosition
    let selected: Bool

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let w = proxy.size.width, h = proxy.size.height
                ZStack {
                    TD.stage
                    Rectangle().fill(TD.outline).frame(height: 7).position(x: w / 2, y: 3.5)
                    UnevenRoundedNotch().fill(TD.ink2).frame(width: 20, height: 5).position(x: w / 2, y: 2.5)
                    switch position {
                    case .topCenter: pill.position(x: w / 2, y: 16)
                    case .bottomCenter: pill.position(x: w / 2, y: h - 11)
                    case .nearCursor:
                        Image(systemName: "cursorarrow").font(.system(size: 12)).foregroundStyle(TD.ink).position(x: w * 0.40, y: h * 0.44)
                        pill.position(x: w * 0.55, y: h * 0.72)
                    case .hidden:
                        Capsule().strokeBorder(TD.ink2, style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])).frame(width: 34, height: 9)
                            .position(x: w / 2, y: 16)
                    }
                }
            }
            .aspectRatio(1.54, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .padding(3)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(selected ? TD.accent : TD.ink2.opacity(0.55), lineWidth: 1.5))
            .padding(.horizontal, 7)
            // The base, with its finger scoop.
            Capsule().fill(selected ? TD.accent : TD.ink2.opacity(0.55)).frame(height: 4)
                .overlay(alignment: .top) { Capsule().fill(TD.card).frame(width: 18, height: 1.5) }
        }
        .accessibilityHidden(true)
    }

    private var pill: some View { Capsule().fill(selected ? TD.accent : TD.ink2).frame(width: 34, height: 9) }

    private struct UnevenRoundedNotch: Shape {
        func path(in r: CGRect) -> Path {
            var path = Path(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height / 2))
            path.addRoundedRect(in: r, cornerSize: CGSize(width: 2, height: 2))
            return path
        }
    }
}

/// The real widget on a plain desktop, playing the sample the Show Preview button plays.
struct WidgetStage: View {
    @ObservedObject var controller: DictationController
    @StateObject private var model = HUDModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var position: HUDPosition { controller.settings.hudPosition }
    /// Whatever changes the widget replays the sample.
    private var scene: [String] {
        let s = controller.settings
        return [s.hudPosition.rawValue, s.hudStyle.rawValue, s.languageMode.rawValue, s.triggerMode.rawValue, "\(s.liveStreamingPreview)"]
    }

    var body: some View {
        ZStack(alignment: position == .bottomCenter ? .bottom : position == .nearCursor ? .center : .top) {
            Color(light: NSColor(hex: 0xDFE3E9), dark: NSColor(hex: 0x34383F))
            // A strip of menu bar or Dock says which edge this is.
            if position == .topCenter || position == .hidden { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 16) }
            if position == .bottomCenter {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.08)).frame(width: 220, height: 14).padding(.bottom, 4)
            }
            if position == .hidden {
                Text("Hidden. The menu bar icon still shows when you are heard").foregroundStyle(TD.ink)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HUDIsland(model: model).padding(.vertical, 28)
            }
        }
        .frame(height: 156)
        .frame(maxWidth: .infinity)
        .clipped()
        .task(id: scene) { await play() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Widget preview")
    }

    /// Three run-throughs, then a still: an endless loop would keep the Mac busy for nothing.
    private func play() async {
        let settings = controller.settings
        model.reset()
        guard settings.hudPosition != .hidden else { return }
        model.isPresented = true
        for _ in 0..<(reduceMotion ? 0 : 3) {
            let start = ProcessInfo.processInfo.systemUptime
            while let state = HUDDemo.state(at: ProcessInfo.processInfo.systemUptime - start, settings: settings) {
                model.show(state, settings: settings)
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            }
            model.wave.reset()
        }
        for step in 0..<50 {
            if let state = HUDDemo.state(at: 0.4 + Double(step) * 0.04, settings: settings) { model.show(state, settings: settings) }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
        }
        model.isPresented = false
    }
}

// MARK: - Engine

/// The engine as a chip, and what it occupies on this Mac, to scale.
struct EngineGraphic: View {
    let files: [ModelFileStatus]

    private var parts: [(name: String, bytes: Int64, color: Color)] {
        func size(_ names: Set<String>) -> Int64 { files.filter { names.contains($0.filename) }.reduce(0) { $0 + $1.sizeBytes } }
        return [("Persian", size(["fa.tzf"]), TD.accent),
                ("Bilingual", size(["en-fa.tzf"]), TD.ink2),
                ("Helpers", size(["silero_vad.onnx", "tinypar.tpar", "tinylid.bin"]), TD.ink2.opacity(0.45))]
    }

    var body: some View {
        let total = max(1, parts.reduce(0) { $0 + $1.bytes })
        HStack(spacing: 24) {
            ChipGraphic().frame(width: 104, height: 104)
            VStack(alignment: .leading, spacing: 0) {
                Text("Everything runs on this Mac").font(.rowStrong)
                Text("A Rust engine and five small models. Your voice never leaves the computer")
                    .font(.note).foregroundStyle(TD.ink2).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                GeometryReader { proxy in
                    HStack(spacing: 2) {
                        ForEach(parts, id: \.name) { part in
                            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(part.color)
                                .frame(width: max(2, (proxy.size.width - 4) * CGFloat(part.bytes) / CGFloat(total)))
                        }
                    }
                }
                .frame(height: 10)
                .padding(.top, 16)
                ViewThatFits(in: .horizontal) {
                    legend(sizes: true)
                    legend(sizes: false)
                }
                .padding(.top, 8)
            }
        }
        .padding(20)
        .background(TD.stage)
        .accessibilityElement(children: .combine)
    }

    private func legend(sizes: Bool) -> some View {
        HStack(spacing: 14) {
            ForEach(parts, id: \.name) { part in
                HStack(spacing: 6) {
                    Circle().fill(part.color).frame(width: 7, height: 7)
                    Text(sizes ? "\(part.name) \(TDFormat.megabytes(part.bytes))" : part.name)
                        .font(.note).foregroundStyle(TD.ink2).fixedSize()
                }
            }
        }
    }
}

private struct ChipGraphic: View {
    var body: some View {
        GeometryReader { proxy in
            let side = proxy.size.width, pin: CGFloat = 9, body = side - pin * 2 - 4
            ZStack {
                ForEach(0..<4, id: \.self) { edge in
                    HStack(spacing: 7) {
                        ForEach(0..<6, id: \.self) { _ in Capsule().fill(TD.ink2.opacity(0.55)).frame(width: 3, height: pin) }
                    }
                    .offset(y: -(side - pin) / 2)
                    .rotationEffect(.degrees(Double(edge) * 90))
                }
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(TD.key)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(TD.outline, lineWidth: 1))
                    .frame(width: body, height: body)
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(TD.outline, lineWidth: 1)
                    .frame(width: body - 16, height: body - 16)
                Mark(size: 40, caret: TD.accent)
            }
            .frame(width: side, height: side)
        }
        .accessibilityHidden(true)
    }
}
