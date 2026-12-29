import AppKit
import SwiftUI

// MARK: - Controller

@MainActor final class FloatingHUDController: HUDPresenting {
    private static let canvas = NSSize(width: 580, height: 200)
    private let model = HUDModel()
    private let panel: NSPanel
    private var hideTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var shown = false

    init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.canvas),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.alphaValue = 0
        let host = NSHostingView(rootView: HUDView(model: model))
        host.sizingOptions = []
        panel.contentView = host
    }

    func update(state: DictationState, settings: DictationSettings) {
        if previewTask != nil {
            // Settings edits arrive as idle updates; they must not cut a running sample short.
            guard state != .idle else { return }
            previewTask?.cancel()
            previewTask = nil
        }
        render(state, settings: settings)
    }

    func showPreviewSample(settings: DictationSettings) {
        guard settings.hudPosition != .hidden else { return }
        // A real dictation always wins over a sample.
        if shown && previewTask == nil { return }
        previewTask?.cancel()
        shown = false
        previewTask = Task { [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            while let state = HUDDemo.state(at: ProcessInfo.processInfo.systemUptime - start, settings: settings) {
                self?.render(state, settings: settings)
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
            }
            self?.previewTask = nil
            self?.hide()
        }
    }

    private func render(_ state: DictationState, settings: DictationSettings) {
        guard state != .idle, settings.hudPosition != .hidden else { hide(); return }
        hideTask?.cancel()
        hideTask = nil
        // Idle is never pushed into the model, so the last message stays legible while it fades.
        guard !shown else { model.show(state, settings: settings); return }
        // A new session starts from a settled layout; leftovers of the last one must not animate.
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            place(settings.hudPosition)
            model.reset()
            model.show(state, settings: settings)
        }
        shown = true
        panel.orderFrontRegardless()
        fade(to: 1, duration: 0.16)
        panel.contentView?.layoutSubtreeIfNeeded()
        DispatchQueue.main.async { [weak self] in
            if let self, self.shown { self.model.isPresented = true }
        }
    }

    private func hide() {
        guard shown else { return }
        shown = false
        model.isPresented = false
        fade(to: 0, duration: 0.28)
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(340))
            guard !Task.isCancelled, let self else { return }
            self.panel.orderOut(nil)
            self.model.reset()
        }
    }

    private func fade(to alpha: CGFloat, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = alpha
        }
    }

    /// Placed once per session: a widget that chases the pointer is a distraction.
    private func place(_ position: HUDPosition) {
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens
        let pointerScreen = screens.first { NSMouseInRect(mouse, $0.frame, false) }
        guard let screen = (position == .nearCursor ? pointerScreen : NSScreen.main) ?? screens.first else { return }
        let area = screen.visibleFrame, size = Self.canvas, inset = HUDView.shadowInset
        var origin = NSPoint(x: area.midX - size.width / 2, y: area.minY + 32 - inset)
        model.growsUp = true
        switch position {
        case .topCenter:
            model.growsUp = false
            // In full screen the menu bar is gone but the notch is not.
            let top = min(area.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
            origin.x = screen.frame.midX - size.width / 2
            origin.y = top - 8 - size.height + inset
        case .nearCursor:
            origin.x = min(max(mouse.x - size.width / 2, area.minX), area.maxX - size.width)
            model.growsUp = mouse.y - area.minY < size.height
            origin.y = model.growsUp ? mouse.y + 18 - inset : mouse.y - 26 - size.height + inset
        case .bottomCenter, .hidden: break
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
    }
}

// MARK: - Sample

/// One scripted dictation: room tone, a sentence, processing, result. 3.8 seconds.
@MainActor enum HUDDemo {
    static let listening = 2.5, transcribing = 0.4, done = 0.9

    static func state(at t: TimeInterval, settings: DictationSettings) -> DictationState? {
        let phrase = settings.languageMode == .english
            ? "Ship the new build and post the release notes for the team"
            : "نسخهٔ جدید رو توی GitHub منتشر کن و لینکش رو برای تیم بفرست"
        if t >= listening + transcribing + done { return nil }
        if t >= listening + transcribing { return .done(text: phrase, transcribeMs: 210) }
        if t >= listening { return .transcribing }
        // The opening pause shows the thread at rest; then syllables rise and fall.
        let onset = min(1, max(0, (t - 0.45) / 0.25))
        let voice = onset * (0.40 + 0.55 * abs(sin(t * 4.1)) * (0.7 + 0.3 * sin(t * 1.9)))
        let bands: [Float] = (0..<12).map { index in
            let i = Double(index)
            return Float(voice * (0.55 + 0.45 * sin(t * (5 + i * 0.7) + i * 1.3)) * (1 - i * 0.03))
        }
        let words = phrase.split(separator: " ")
        let progress = (t - 0.6) / (listening - 0.8)
        let heard = progress > 0 ? min(words.count, Int(progress * Double(words.count)) + 1) : 0
        return .listening(level: Float(voice), bands: bands,
                          liveText: settings.liveStreamingPreview ? words.prefix(heard).joined(separator: " ") : "",
                          elapsed: t, handsFree: settings.triggerMode == .doubleTapToggle)
    }
}

// MARK: - Model

@MainActor final class HUDModel: ObservableObject {
    enum Phase: Equatable { case listening, transcribing, done, error }

    @Published var phase: Phase = .listening
    @Published var liveText = ""
    @Published var elapsed: TimeInterval = 0
    @Published var handsFree = false
    @Published var message = ""
    @Published var transcribeMs = 0
    @Published var language: DictationLanguageMode = .persian
    /// Every timeline in the widget is paused unless this is set, so a hidden widget costs nothing.
    @Published var isPresented = false
    @Published var growsUp = false
    /// The microphone feeds this directly: the wave reads it every frame without rebuilding views.
    let wave = WaveDynamics()

    func show(_ state: DictationState, settings: DictationSettings) {
        set(\.language, settings.languageMode)
        switch state {
        case .idle: break
        case let .listening(level, bands, text, elapsed, handsFree):
            set(\.phase, .listening)
            wave.hear(level: Double(level), bands: bands.map { Double($0) })
            // The timer shows whole seconds, so skip needless invalidation in between.
            if Int(elapsed) != Int(self.elapsed) || elapsed < self.elapsed { self.elapsed = elapsed }
            set(\.handsFree, handsFree)
            set(\.liveText, settings.hudStyle == .expanded && settings.liveStreamingPreview
                ? text.split(whereSeparator: \.isWhitespace).joined(separator: " ") : "")
        case .transcribing:
            wave.converge()
            set(\.phase, .transcribing)
        case let .done(text, ms):
            set(\.message, text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
            set(\.transcribeMs, ms)
            set(\.phase, .done)
        case let .error(text):
            set(\.message, TDFormat.message(text))
            set(\.phase, .error)
        }
    }
    func reset() {
        phase = .listening
        liveText = ""
        elapsed = 0
        isPresented = false
        wave.reset()
    }
    private func set<T: Equatable>(_ path: ReferenceWritableKeyPath<HUDModel, T>, _ value: T) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }
}

// MARK: - Voice physics

/// Critically damped spring: follows the microphone's 25 Hz steps without a visible corner.
private struct Spring {
    var value = 0.0
    private var velocity = 0.0
    mutating func follow(_ target: Double, stiffness w: Double, _ dt: Double) {
        // Closed form, so a dropped frame cannot make it explode.
        let offset = value - target, decay = exp(-w * dt), push = (velocity + w * offset) * dt
        value = target + (offset + push) * decay
        velocity = (velocity - w * push) * decay
    }
}

struct WaveFrame {
    static let ribbons = 5
    /// 0 is a silent room, 1 is a full voice.
    var energy = 0.0
    /// Height of each ribbon, 0...1. Every ribbon listens to its own part of the spectrum.
    var height = [Double](repeating: 0, count: ribbons)
    var phase = [0.4, 2.3, 4.4, 1.2, 5.6]
    /// 0 is silk across the island, 1 is a closed orbit.
    var focus = 0.0
    var orbit = 0.0
}

@MainActor final class WaveDynamics {
    private var level = 0.0, target = 0.0, clock = 0.0
    private var heard = [Double](repeating: 0, count: WaveFrame.ribbons)
    private var energy = Spring(), focus = Spring()
    private var springs = [Spring](repeating: Spring(), count: WaveFrame.ribbons)
    private var last: Date?
    private(set) var frame = WaveFrame()

    /// Bands behind each ribbon: the deep ones carry the body of the voice, the front ones its edge.
    private static let ranges = [0..<4, 6..<10, 2..<6, 8..<12, 1..<5]
    private static let pace = [0.62, -0.78, 0.90, -1.12, 1.24]

    func hear(level: Double, bands: [Double]) {
        // Room tone sits below this gate, so silence draws calm silk.
        let gate = min(1, max(0, (level - 0.03) / 0.12))
        self.level = gate * gate * (3 - 2 * gate) * pow(min(1, level), 0.6)
        for (index, range) in Self.ranges.enumerated() {
            let part = bands.dropFirst(range.lowerBound).prefix(range.count)
            heard[index] = part.isEmpty ? 0 : min(1, max(0, part.reduce(0, +) / Double(part.count)))
        }
        target = 0
    }
    func converge() {
        if target == 0 { frame.orbit = 0 }
        (target, level) = (1, 0)
    }
    func reset() {
        (level, target, clock) = (0, 0, 0)
        heard = Array(repeating: 0, count: WaveFrame.ribbons)
        (energy, focus) = (Spring(), Spring())
        springs = Array(repeating: Spring(), count: WaveFrame.ribbons)
        last = nil
        frame = WaveFrame()
    }

    /// `calm` keeps the size honest but stops everything from travelling (Reduce Motion).
    func advance(to date: Date, calm: Bool = false) -> WaveFrame {
        let dt = min(0.05, max(0, last.map { date.timeIntervalSince($0) } ?? 1.0 / 60))
        last = date
        guard dt > 0 else { return frame }
        clock += dt
        // A voice arrives quickly and leaves slowly.
        energy.follow(level, stiffness: level > energy.value ? 24 : 10, dt)
        focus.follow(target, stiffness: 20, dt)
        let e = min(1, max(0, energy.value))
        for index in springs.indices {
            springs[index].follow(heard[index], stiffness: 14 + Double(index) * 1.5, dt)
            let breath = 0.13 + (calm ? 0 : 0.045 * sin(clock * 1.25 + Double(index) * 1.1))
            frame.height[index] = min(1, max(0, breath + e * (0.58 + 0.86 * springs[index].value)))
            if !calm { frame.phase[index] += dt * Self.pace[index] * (0.85 + 3.6 * e) }
        }
        frame.energy = e
        frame.focus = min(1, max(0, focus.value))
        if !calm { frame.orbit += dt * (2.2 + 4.2 * frame.focus) }
        return frame
    }
}

// MARK: - Silk

/// Five translucent ribbons of light, woven back to front.
///
/// Each ribbon is a filled band between two waves. Its leading edge is a bright filament that swells
/// where the silk turns towards the viewer and vanishes where it turns away; behind it the light falls
/// off across the width of the band. The far ribbons are out of focus, the near ones are sharp and take
/// a little light from whatever they pass in front of. Everything adds up, so crossings burn white.
/// While processing, the same ribbons close into a small orbit.
struct SilkRibbons: View {
    let wave: WaveDynamics
    let running: Bool
    @Environment(\.accessibilityReduceMotion) private var calm

    /// Drawn past the layout slot, so the bloom never meets an edge.
    static let bleed: CGFloat = 20

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !running)) { timeline in
            let frame = wave.advance(to: timeline.date, calm: calm)
            Canvas { context, size in Self.draw(frame, in: context, size: size) }
        }
        .padding(.horizontal, -Self.bleed)
        .accessibilityHidden(true)
    }

    private struct Ribbon {
        let left: UInt32, middle: UInt32, right: UInt32   // light along the ribbon
        let crest: UInt32
        let turns: Double, knots: Double                  // half waves each side; whole on the orbit
        let twist: Double                                 // how far the trailing edge lags
        let size: Double, light: Double
        let haze: CGFloat                                 // defocus
        let cover: Double                                 // how much it hides of what lies behind
    }
    private static let ribbons = [
        Ribbon(left: 0x1430FF, middle: 0x2348FF, right: 0x5A2BFF, crest: 0x5C7DFF,
               turns: 1.05, knots: 1, twist: 1.50, size: 1.00, light: 0.75, haze: 2.4, cover: 0),
        Ribbon(left: 0x7A3CFF, middle: 0xC04DFF, right: 0xFF4FC3, crest: 0xF0A6FF,
               turns: 1.45, knots: 2, twist: 1.25, size: 0.88, light: 0.70, haze: 1.2, cover: 0.15),
        Ribbon(left: 0x0AA5FF, middle: 0x1F6BFF, right: 0x3D4DFF, crest: 0x8CC4FF,
               turns: 1.25, knots: 1, twist: 1.40, size: 0.96, light: 0.80, haze: 0.5, cover: 0.25),
        Ribbon(left: 0xFF5FD2, middle: 0x8A6BFF, right: 0x3FA0FF, crest: 0xE6D4FF,
               turns: 1.70, knots: 2, twist: 1.10, size: 0.74, light: 0.62, haze: 0, cover: 0.30),
        Ribbon(left: 0x2BF0E0, middle: 0x28D4FF, right: 0x2E8BFF, crest: 0xE9FCFF,
               turns: 1.40, knots: 1, twist: 1.20, size: 0.92, light: 0.85, haze: 0, cover: 0.38)
    ]
    private static let steps = 76
    private static let layers = 13
    private static let orbitRadius = 9.0

    /// The two edges of a ribbon, and the inner side of its filament.
    private struct Weave {
        var crest = [CGPoint](), inner = [CGPoint](), trail = [CGPoint]()

        func band(to depth: Double) -> Path {
            Self.fill(crest, zip(crest, trail).map { CGPoint(x: $0.x + ($1.x - $0.x) * depth, y: $0.y + ($1.y - $0.y) * depth) })
        }
        var filament: Path { Self.fill(crest, inner) }
        var edge: Path { Path { $0.addLines(crest) } }
        private static func fill(_ a: [CGPoint], _ b: [CGPoint]) -> Path {
            var path = Path()
            path.addLines(a)
            for point in b.reversed() { path.addLine(to: point) }
            path.closeSubpath()
            return path
        }
    }

    private static func draw(_ frame: WaveFrame, in base: GraphicsContext, size: CGSize) {
        let focus = frame.focus * frame.focus * (3 - 2 * frame.focus)
        let weaves = ribbons.indices.map { weave($0, frame, focus, size) }
        let shades = ribbons.indices.map { index in
            shading([ribbons[index].left, ribbons[index].middle, ribbons[index].right], index, frame, focus, size)
        }

        // Atmosphere: each ribbon lights the dark around it.
        base.drawLayer { layer in
            layer.addFilter(.blur(radius: 8))
            layer.blendMode = .plusLighter
            layer.opacity = 0.34 + 0.30 * frame.energy
            for index in ribbons.indices { layer.fill(weaves[index].band(to: 0.8), with: shades[index]) }
        }

        for (index, ribbon) in ribbons.enumerated() {
            let weave = weaves[index]
            if ribbon.cover > 0 {
                var shadow = base
                shadow.blendMode = .destinationOut
                shadow.opacity = ribbon.cover * (1 - 0.5 * focus)
                shadow.fill(weave.band(to: 0.7), with: .color(.black))
            }
            base.drawLayer { layer in
                if ribbon.haze > 0 { layer.addFilter(.blur(radius: ribbon.haze)) }
                layer.blendMode = .plusLighter
                // Thin sheets on top of each other: dense at the crest, clear at the trailing edge.
                layer.opacity = ribbon.light * (0.80 + 0.35 * frame.energy) * 1.7 / Double(layers)
                for step in 1...layers {
                    layer.fill(weave.band(to: pow(Double(step) / Double(layers), 1.5)), with: shades[index])
                }
            }
        }

        // Filaments last, once as glow and once sharp.
        let crests = ribbons.indices.map { shading([ribbons[$0].crest], $0, frame, focus, size) }
        base.drawLayer { layer in
            layer.addFilter(.blur(radius: 2.4))
            layer.blendMode = .plusLighter
            layer.opacity = 0.85
            for index in 1..<ribbons.count { layer.stroke(weaves[index].filament, with: shades[index], lineWidth: 1.2) }
        }
        var sharp = base
        sharp.blendMode = .plusLighter
        for index in 1..<ribbons.count {
            sharp.opacity = [0, 0.45, 0.65, 0.85, 1][index]
            sharp.fill(weaves[index].filament, with: crests[index])
            // A hair along the whole edge carries it through the points where the ribbon turns over.
            sharp.stroke(weaves[index].edge, with: crests[index], lineWidth: 0.5)
        }
    }

    private static func weave(_ index: Int, _ frame: WaveFrame, _ focus: Double, _ size: CGSize) -> Weave {
        let ribbon = ribbons[index]
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let reach = size.width / 2
        // The silk shortens to one circumference while it curls, so it closes without crossing itself.
        let half = reach + (.pi * orbitRadius - reach) * (1 - pow(1 - focus, 5))
        let curl = Double.pi * focus
        let swing = (size.height / 2 - 5) * frame.height[index] * ribbon.size * (1 - focus) + 3.6 * focus
        let turns = ribbon.turns + (ribbon.knots - ribbon.turns) * focus
        let turn = focus * frame.orbit * (index.isMultiple(of: 2) ? 0.8 : -0.6)
        let lean = (cos: cos(turn), sin: sin(turn))

        var weave = Weave()
        for step in 0...steps {
            let u = Double(step) / Double(steps) * 2 - 1
            // A bell that truly reaches zero, so nothing is ever cut off at the ends.
            let bell = (exp(-3.7 * u * u) - exp(-3.7)) / (1 - exp(-3.7))
            let window = bell + (1 - bell) * focus
            let theta = turns * .pi * u + frame.phase[index]
            let crest = swing * window * (0.86 * sin(theta) + 0.14 * (1 - focus) * sin(theta * 1.8 - frame.phase[index] * 0.5))
            let trail = swing * window * 0.66 * sin(theta + ribbon.twist)
            // Positive where the edge turns towards the viewer.
            let toward = max(0, 0.35 + 0.65 * cos(theta - 0.9))
            let weight = pow(window, 0.6) * (0.45 + (1.1 + 1.3 * frame.energy) * toward * toward) * (1 - 0.35 * focus)
            let side = trail >= crest ? 1.0 : -1.0

            func place(_ y: Double) -> CGPoint {
                var x = half * u, up = y
                if curl > 0.001 {
                    let radius = half / curl
                    x = (radius - y) * sin(curl * u)
                    up = radius * (0.5 + 0.5 * cos(curl)) - (radius - y) * cos(curl * u)
                }
                return CGPoint(x: center.x + x * lean.cos - up * lean.sin, y: center.y + x * lean.sin + up * lean.cos)
            }
            weave.crest.append(place(crest))
            weave.trail.append(place(trail))
            // Never thicker than the band itself: where the ribbon is edge-on it narrows to a hair.
            weave.inner.append(place(crest + side * min(weight, 0.45 + abs(trail - crest) * 0.45)))
        }
        return weave
    }

    /// Across the island the light dies away at both ends; on the orbit it trails behind a bright head.
    private static func shading(_ colors: [UInt32], _ index: Int, _ frame: WaveFrame, _ focus: Double, _ size: CGSize) -> GraphicsContext.Shading {
        func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * focus }
        let left = Color(hex: colors[0]), middle = Color(hex: colors[colors.count / 2]), right = Color(hex: colors[colors.count - 1])
        let gradient = Gradient(stops: [
            .init(color: left.opacity(mix(0, 0.25)), location: 0),
            .init(color: left.opacity(mix(0.30, 0.35)), location: 0.18),
            .init(color: left.opacity(mix(0.95, 0.55)), location: 0.36),
            .init(color: middle.opacity(mix(1, 0.8)), location: 0.5),
            .init(color: right.opacity(mix(0.95, 0.95)), location: 0.64),
            .init(color: right.opacity(mix(0.30, 1)), location: 0.82),
            .init(color: right.opacity(mix(0, 1)), location: 1)
        ])
        let head = frame.orbit * 1.5 + Double(index) * 0.5
        let cx = size.width / 2, cy = size.height / 2
        func end(_ sign: Double) -> CGPoint {
            CGPoint(x: mix(cx + sign * cx, cx + sign * 13 * cos(head)), y: mix(cy, cy + sign * 13 * sin(head)))
        }
        return .linearGradient(gradient, startPoint: end(-1), endPoint: end(1))
    }
}

// MARK: - View

private extension Color {
    static let ice = Color(hex: 0xF4FAFF)
    static let glacier = Color(hex: 0x7BE4FF)
}

struct HUDView: View {
    static let shadowInset: CGFloat = 40
    @ObservedObject var model: HUDModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let anchor: UnitPoint = model.growsUp ? .bottom : .top
        let still = model.isPresented || reduceMotion
        HUDIsland(model: model)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.growsUp ? .bottom : .top)
            // It grows out of the edge it lives on, the way the Dynamic Island does.
            .scaleEffect(still ? 1 : 0.88, anchor: anchor)
            .animation(.spring(response: 0.38, dampingFraction: 0.78), value: model.isPresented)
            .padding(.vertical, Self.shadowInset)
            .environment(\.colorScheme, .dark)
    }
}

struct HUDIsland: View {
    static let height: CGFloat = 54
    private static let openWidth: CGFloat = 440

    @ObservedObject var model: HUDModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Closing for the fifth of a second that processing takes would only flicker.
    private var open: Bool {
        !model.liveText.isEmpty && (model.phase == .listening || model.phase == .transcribing)
    }
    private var width: CGFloat? {
        switch model.phase {
        case .listening: open ? Self.openWidth : model.handsFree ? 436 : 380
        case .transcribing: open ? Self.openWidth : 174
        case .done, .error: nil
        }
    }
    private var spring: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.40, dampingFraction: 0.84)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.height / 2, style: .circular)
        VStack(spacing: 0) {
            Group {
                switch model.phase {
                case .listening, .transcribing: session.transition(Self.handOff)
                case .done: done.transition(Self.handOff)
                case .error: failure.transition(Self.handOff)
                }
            }
            .frame(height: Self.height)
            if open {
                Rectangle().fill(.white.opacity(0.08)).frame(height: 1).padding(.horizontal, 20).transition(.opacity)
                LiveLine(text: model.liveText, width: Self.openWidth, dimmed: model.phase == .transcribing)
                    .transition(Self.handOff)
            }
        }
        .frame(width: width)
        .fixedSize()
        .foregroundStyle(Color.ice)
        .background(Obsidian(radius: Self.height / 2))
        .clipShape(shape)
        // One quiet line all around. All the light belongs to the voice.
        .overlay(shape.strokeBorder(.white.opacity(0.11), lineWidth: 1).allowsHitTesting(false))
        .background(IslandShadow(radius: Self.height / 2))
        .animation(spring, value: open)
        .animation(spring, value: model.phase)
        .animation(spring, value: model.handsFree)
        .leftToRight()
    }

    /// The old words leave before the new ones arrive, so two lines never blur into each other.
    private static let handOff = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.20).delay(0.08)),
        removal: .opacity.animation(.easeOut(duration: 0.08)))

    // MARK: Listening and transcribing

    /// Both phases share one ribbon, so the voice itself closes into the orbit.
    private var session: some View {
        let live = model.phase == .listening
        return HStack(spacing: 0) {
            HStack(spacing: 9) {
                if live {
                    SpatialDot(wave: model.wave, running: model.isPresented).transition(Self.handOff)
                    Text(TDFormat.clock(model.elapsed)).font(.td(12.5, .medium, tabular: true)).fixedSize().transition(Self.handOff)
                }
            }
            .frame(width: live ? 56 : 0, alignment: .leading)
            SilkRibbons(wave: model.wave, running: model.isPresented)
                .frame(maxWidth: live ? .infinity : 30)
                .padding(.horizontal, live ? 12 : 0)
            ZStack(alignment: live ? .trailing : .leading) {
                if live {
                    HStack(spacing: 8) {
                        if model.handsFree { handsFreeHint.transition(Self.handOff) }
                        LanguageTag(text: model.language.shortBadge)
                    }
                    .transition(Self.handOff)
                } else {
                    Text("Transcribing…").font(.td(13)).fixedSize()
                        // Waits until the orbit has cleared the space.
                        .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.12)),
                                                removal: .opacity.animation(.easeOut(duration: 0.08))))
                }
            }
            .frame(width: live ? (model.handsFree ? 112 : 56) : 94, alignment: live ? .trailing : .leading)
            .padding(.leading, live ? 0 : 13)
            if !live { Spacer(minLength: 0) }
        }
        .padding(.leading, live ? 18 : 14)
        .padding(.trailing, 14)
    }

    private var handsFreeHint: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock.fill").font(.system(size: 9.5))
            Text("Esc").font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(Color.ice.opacity(0.62))
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hands-free, press Esc to cancel")
    }

    // MARK: Results

    private var done: some View {
        HStack(spacing: 11) {
            DoneMark()
            line(model.message, limit: 380)
            Text(TDFormat.milliseconds(model.transcribeMs))
                .font(.td(11.5, .medium, tabular: true)).foregroundStyle(Color.glacier.opacity(0.9))
                .fixedSize()
        }
        .padding(.leading, 13)
        .padding(.trailing, 18)
        .accessibilityElement(children: .combine)
    }

    private var failure: some View {
        HStack(spacing: 10) {
            Circle().fill(Color(hex: 0xFFB340)).frame(width: 7, height: 7).accessibilityHidden(true)
            line(model.message, limit: 400)
        }
        .padding(.horizontal, 18)
        .accessibilityElement(children: .combine)
    }

    /// One line at its natural width, up to a limit.
    private func line(_ text: String, limit: CGFloat) -> some View {
        let natural = (directed(text) as NSString).size(withAttributes: [.font: TDTypeface.font(13, .regular)]).width
        return Text(directed(text)).font(.td(13)).lineLimit(1).truncationMode(.tail)
            .naturalDirection(for: text)
            .frame(width: min(limit, ceil(natural) + 2), alignment: .leading)
    }
}

// MARK: - Island parts

/// Black glass: dark enough to hold white text above 12:1 even over a white document.
private struct Obsidian: View {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        ZStack {
            if !opaque { HUDMaterial(cornerRadius: radius) }
            Color(hex: 0x020203).opacity(opaque ? 1 : 0.975)
        }
    }
}

/// Only the part outside the capsule is drawn, otherwise the shadow would dirty the glass.
private struct IslandShadow: View {
    let radius: CGFloat
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        ZStack {
            shape.fill(.black.opacity(0.34)).blur(radius: 12).offset(y: 7)
            shape.fill(.black.opacity(0.28)).blur(radius: 1.5).offset(y: 0.5)
        }
        .mask(Cutout(radius: radius).fill(style: FillStyle(eoFill: true)))
        .allowsHitTesting(false)
    }
    private struct Cutout: Shape {
        let radius: CGFloat
        func path(in rect: CGRect) -> Path {
            var path = Path(rect.insetBy(dx: -50, dy: -50))
            path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius), style: .circular)
            return path
        }
    }
}

/// A point of light that brightens with the voice.
private struct SpatialDot: View {
    let wave: WaveDynamics
    let running: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !running)) { _ in
            let energy = wave.frame.energy
            Circle().fill(Color.ice).frame(width: 5, height: 5)
                .background(Circle().fill(Color.glacier.opacity(0.45 + 0.4 * energy)).frame(width: 9, height: 9).blur(radius: 2.5))
                .background(Circle().fill(Color(hex: 0x2E6BFF, 0.35 + 0.5 * energy)).frame(width: 16, height: 16).blur(radius: 5))
        }
        .frame(width: 7, height: 7)
        .accessibilityLabel("Listening")
    }
}

private struct LanguageTag: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.ice.opacity(0.78))
            .padding(.horizontal, 8)
            .frame(height: 20)
            .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
            .fixedSize()
    }
}

/// The orbit fills in and a check draws itself, once.
private struct DoneMark: View {
    @ViewState private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Circle().fill(Color.ice)
            .overlay {
                Tick().trim(from: 0, to: drawn || reduceMotion ? 1 : 0)
                    .stroke(Color(hex: 0x030406), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .frame(width: 9, height: 6.5)
            }
            .frame(width: 20, height: 20)
            // The orbit lands as a coin: it turns once to face the reader.
            .rotation3DEffect(.degrees(drawn || reduceMotion ? 0 : -100), axis: (x: 0.25, y: 1, z: 0), perspective: 0.7)
            .onAppear { withAnimation(.easeOut(duration: 0.32)) { drawn = true } }
            .accessibilityLabel("Done")
    }
    private struct Tick: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.52))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.36, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            return path
        }
    }
}

/// One line of live text. Once it is longer than the island, older words glide out through a soft
/// edge and the newest word stays in place.
private struct LiveLine: View {
    let text: String
    let width: CGFloat
    let dimmed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let edge: CGFloat = 22

    var body: some View {
        let rtl = isPredominantlyRTL(text)
        let room = width - Self.edge * 2
        let natural = (directed(text) as NSString).size(withAttributes: [.font: TDTypeface.font(15, .regular)]).width
        let overflow = max(0, ceil(natural) + 2 - room)
        // Every edge is explicit here, so the line works the same in both directions.
        Text(directed(text))
            .font(.td(15))
            .lineLimit(1)
            .fixedSize()
            .transaction { $0.animation = nil }
            .offset(x: rtl ? overflow : -overflow)
            .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.92), value: overflow)
            .frame(width: room, alignment: rtl ? .trailing : .leading)
            .padding(.horizontal, Self.edge)
            .frame(height: 44)
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: Self.edge)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: Self.edge)
                }
            }
            .opacity(dimmed ? 0.55 : 0.96)
    }
}
