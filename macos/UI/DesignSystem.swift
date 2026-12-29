import AppKit
import SwiftUI

/// The macOS 27 SDK turned `@State` into a macro whose compiler plugin ships only with Xcode.
/// This names the property wrapper underneath, so the app builds with the Command Line Tools.
typealias ViewState<Value> = SwiftUI.State<Value>

// MARK: - Tokens

extension Color {
    init(hex: UInt32, _ opacity: Double = 1) { self.init(nsColor: NSColor(hex: hex, opacity)) }
    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
}
extension NSColor {
    convenience init(hex: UInt32, _ opacity: Double = 1) {
        self.init(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: opacity)
    }
}

/// Flat and neutral. Depth is one surface step and a hairline; the only colors are the Mac's own
/// accent (selection, the one primary action) and the system's status colors.
enum TD {
    /// Opaque on purpose: the system's sidebar material picks up the wallpaper and turns brown.
    static let sidebar = Color(light: NSColor(hex: 0xF5F5F7), dark: NSColor(hex: 0x222226))
    static let canvas = Color(light: NSColor(hex: 0xFAFAFC), dark: NSColor(hex: 0x1C1C1F))
    static let card = Color(light: NSColor(hex: 0xFFFFFF), dark: NSColor(hex: 0x28282C))
    /// Where illustrations sit, one step below the card.
    static let stage = Color(light: NSColor(hex: 0xF1F2F5), dark: NSColor(hex: 0x212125))
    /// Raised part of a control: segmented thumb, keycap.
    static let key = Color(light: NSColor(hex: 0xFFFFFF), dark: NSColor(hex: 0x46464B))
    static let fill = Color.primary.opacity(0.07)
    static let hairline = Color.primary.opacity(0.08)
    static let outline = Color.primary.opacity(0.14)

    static let ink = Color(light: NSColor(hex: 0x1D1D1F), dark: NSColor(hex: 0xF2F2F4))
    /// 5.6:1 on a light card, 6.3:1 on a dark one.
    static let ink2 = Color(light: NSColor(hex: 0x68686E), dark: NSColor(hex: 0xA6A6AC))

    static let accent = Color(nsColor: .controlAccentColor)
    static let onAccent = Color(nsColor: .alternateSelectedControlTextColor)
    static let good = Color(nsColor: .systemGreen)
    static let warn = Color(nsColor: .systemOrange)
    static let bad = Color(nsColor: .systemRed)

    static let cardRadius: CGFloat = 12
    static let controlRadius: CGFloat = 7
    static let gutter: CGFloat = 16
    static let rowHeight: CGFloat = 44

    static let quick = Animation.easeOut(duration: 0.16)
}

// MARK: - Typography

/// SF Pro draws Latin and digits, Vazirmatn draws Persian. Both live in one font, so mixed
/// sentences such as «توی T3 Code دیپلوی کن» keep each script in its proper typeface.
/// Without Vazirmatn the system cascade (SF Arabic) takes over.
@MainActor enum TDTypeface {
    private static let hasVazirmatn = NSFontManager.shared.availableMembers(ofFontFamily: "Vazirmatn") != nil
    private static var cache: [String: NSFont] = [:]

    static func font(_ size: CGFloat, _ weight: NSFont.Weight, tabular: Bool = false) -> NSFont {
        let key = "\(size)|\(weight.rawValue)|\(tabular)"
        if let hit = cache[key] { return hit }
        let base = tabular ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                           : NSFont.systemFont(ofSize: size, weight: weight)
        var result = base
        if hasVazirmatn {
            let persian = NSFontDescriptor(fontAttributes: [
                .family: "Vazirmatn", .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue]
            ])
            let descriptor = base.fontDescriptor.addingAttributes([.cascadeList: [persian]])
            result = NSFont(descriptor: descriptor, size: size) ?? base
        }
        cache[key] = result
        return result
    }
}

@MainActor extension Font {
    static func td(_ size: CGFloat, _ weight: NSFont.Weight = .regular, tabular: Bool = false) -> Font {
        Font(TDTypeface.font(size, weight, tabular: tabular) as CTFont)
    }
    // The whole app outside the HUD uses these three levels.
    static var heading: Font { td(18, .semibold, tabular: true) }
    static var row: Font { td(13, .regular, tabular: true) }
    static var rowStrong: Font { td(13, .medium, tabular: true) }
    static var note: Font { td(11.5, .regular, tabular: true) }
    /// File names.
    static var file: Font { .system(size: 11.5, design: .monospaced) }
}

// MARK: - Text direction

/// Persian sentences full of English tech terms still read right to left, so a third of the
/// letters being Persian is enough. A plain majority would misplace them.
func isPredominantlyRTL(_ text: String) -> Bool {
    var rtl = 0, letters = 0
    for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
        letters += 1
        switch scalar.value {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF: rtl += 1
        default: break
        }
    }
    return letters > 0 && rtl * 3 >= letters
}

/// Text layout picks a paragraph's direction from its first letter, which scrambles Persian
/// sentences that open with an English word («GitHub رو باز کن»). An invisible mark settles it.
func directed(_ text: String) -> String {
    let mark = isPredominantlyRTL(text) ? "\u{200F}" : "\u{200E}"
    return text.split(separator: "\n", omittingEmptySubsequences: false).map { mark + $0 }.joined(separator: "\n")
}

extension View {
    /// Lays out a transcript in its own direction, whatever the surrounding interface uses.
    func naturalDirection(for text: String) -> some View {
        environment(\.layoutDirection, isPredominantlyRTL(text) ? .rightToLeft : .leftToRight)
    }
    /// The interface is English and left to right, whatever language the Mac runs in.
    func appChrome() -> some View { font(.row).foregroundStyle(TD.ink).leftToRight() }
    func leftToRight() -> some View {
        environment(\.layoutDirection, .leftToRight).environment(\.locale, Locale(identifier: "en_US"))
    }
}

// MARK: - Formatting and copy

@MainActor enum TDFormat {
    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "en_US")
        return formatter
    }()

    static func ago(_ date: Date) -> String {
        Date().timeIntervalSince(date) < 60 ? "just now" : relative.localizedString(for: date, relativeTo: Date())
    }
    static func readout(_ value: Int) -> String { value.formatted(.number.locale(Locale(identifier: "en_US"))) }
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
    static func milliseconds(_ value: Int) -> String {
        value < 1000 ? "\(value)ms" : String(format: "%.1fs", Double(value) / 1000)
    }
    static func megabytes(_ bytes: Int64) -> String { String(format: "%.1f MB", Double(bytes) / 1_000_000) }

    /// Core states the problem; the interface also says what to do next.
    static func message(_ core: String) -> String {
        switch core {
        case "Microphone permission required.": "Allow microphone access in System Settings"
        case "Models are loading.": "Models are still loading, try again in a moment"
        case "No microphone audio received.": "No sound from the microphone"
        case "No speech detected.": "No speech heard"
        case "Automatic paste unavailable. Check the clipboard.": "Copied. Press ⌘V to paste"
        default: core
        }
    }
}

extension DictationLanguageMode {
    static let pickerOrder: [DictationLanguageMode] = [.persian, .autoFaEn, .english]
    var segment: String {
        switch self { case .persian: "Persian"; case .autoFaEn: "Auto"; case .english: "English" }
    }
}
extension HoldHotkey {
    var legend: String {
        switch self {
        case .fnKey: "fn"
        case .leftControl, .rightControl: "control"
        case .leftOption, .rightOption: "option"
        case .rightCommand: "command"
        }
    }
    var spokenName: String { self == .fnKey ? "fn" : displayName }
}
extension TriggerMode {
    static let displayOrder: [TriggerMode] = [.hybrid, .holdToTalk, .doubleTapToggle]
    var title: String {
        switch self { case .hybrid: "Hybrid"; case .holdToTalk: "Hold"; case .doubleTapToggle: "Double-tap" }
    }
    var holds: Bool { self != .doubleTapToggle }
    var doubleTaps: Bool { self != .holdToTalk }
    /// What the hands do, in one line.
    func instruction(for key: HoldHotkey) -> String {
        switch self {
        case .hybrid: "Hold \(key.spokenName) while you talk, or double-tap it to go hands-free"
        case .holdToTalk: "Listens while you hold \(key.spokenName)"
        case .doubleTapToggle: "Double-tap \(key.spokenName) to start, then tap once to stop"
        }
    }
}
extension HUDPosition {
    static let displayOrder: [HUDPosition] = [.topCenter, .bottomCenter, .nearCursor, .hidden]
}
extension PasteMode {
    var detail: String {
        switch self {
        case .pasteAndRestoreClipboard: "Recommended. Text lands where you type and your clipboard stays as it was"
        case .pasteKeepClipboard: "Text lands where you type and is ready to paste again"
        case .copyOnly: "Text goes to the clipboard and nothing is typed"
        }
    }
}
extension SoundOption {
    var title: String {
        switch self {
        case .softChime: "Soft Chime"
        case .softTap: "Soft Tap"
        case .none: "None"
        default: displayName
        }
    }
}

// MARK: - Materials

/// The blurred desktop behind the floating widget.
struct HUDMaterial: NSViewRepresentable {
    /// Behind-window blur ignores SwiftUI clipping, so rounded corners need a mask image.
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.maskImage = Self.mask(cornerRadius)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    private static func mask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

// MARK: - Grouped rows

/// An inset group of rows, as in System Settings: heading above, one flat card, optional note below.
struct SettingsGroup<Content: View>: View {
    var title: String?
    var note: String?
    @ViewBuilder let content: Content

    init(_ title: String? = nil, note: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.rowStrong).padding(.horizontal, TD.gutter).accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity)
                .card()
            if let note {
                Text(note).font(.note).foregroundStyle(TD.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, TD.gutter)
            }
        }
    }
}

extension View {
    func card() -> some View {
        let shape = RoundedRectangle(cornerRadius: TD.cardRadius, style: .continuous)
        return background(shape.fill(TD.card))
            .clipShape(shape)
            .overlay(shape.strokeBorder(TD.hairline, lineWidth: 1).allowsHitTesting(false))
    }
}

/// Separates rows inside a group, inset to the label column.
struct Hairline: View {
    var inset: CGFloat = TD.gutter
    var body: some View {
        Rectangle().fill(TD.hairline).frame(height: 1).padding(.leading, inset).accessibilityHidden(true)
    }
}

struct RowLabel: View {
    let title: String
    var detail: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.row)
            if let detail {
                Text(detail).font(.note).foregroundStyle(TD.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Label on the reading edge, control on the far edge.
struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: Control
    var body: some View {
        HStack(spacing: 16) {
            RowLabel(title: title, detail: detail)
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, TD.gutter)
        .padding(.vertical, detail == nil ? 8 : 10)
        .frame(minHeight: TD.rowHeight)
    }
}

struct SwitchRow: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool
    var body: some View {
        SettingsRow(title: title, detail: detail) {
            Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}

/// Something is missing or broken, with the button that fixes it.
struct AttentionRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let control: Control
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13)).foregroundStyle(TD.warn)
            RowLabel(title: title, detail: detail).textSelection(.enabled)
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, TD.gutter)
        .padding(.vertical, detail == nil ? 8 : 10)
        .frame(minHeight: TD.rowHeight)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Controls

struct FlatButtonStyle: ButtonStyle {
    enum Kind { case primary, standard, destructive }
    var kind: Kind = .standard

    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, kind: kind) }

    private struct Styled: View {
        let configuration: Configuration
        let kind: Kind
        @Environment(\.isEnabled) private var enabled
        @ViewState private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: TD.controlRadius, style: .continuous)
            let primary = kind == .primary && enabled
            let shade = configuration.isPressed ? 0.12 : hovering && enabled ? 0.05 : 0
            configuration.label
                .font(.rowStrong)
                .foregroundStyle(primary ? TD.onAccent : kind == .destructive ? TD.bad : TD.ink)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(shape.fill(primary ? TD.accent : TD.fill))
                .overlay(shape.fill((primary ? Color.black : .primary).opacity(shade)).allowsHitTesting(false))
                .contentShape(shape)
                .opacity(enabled ? 1 : 0.45)
                .fixedSize()
                .onHover { hovering = $0 }
                .animation(TD.quick, value: hovering)
        }
    }
}

/// The macOS segmented control, redrawn flat.
struct Segmented<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @Namespace private var slot

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let selected = option.value == selection
                Button { withAnimation(TD.quick) { selection = option.value } } label: {
                    Text(option.title)
                        .font(selected ? .rowStrong : .row)
                        .foregroundStyle(TD.ink)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(TD.key)
                                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(TD.hairline, lineWidth: 1))
                                    .matchedGeometryEffect(id: "thumb", in: slot)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: TD.controlRadius, style: .continuous).fill(TD.fill))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

struct LanguagePicker: View {
    @Binding var selection: DictationLanguageMode
    var body: some View {
        Segmented(label: "Spoken language",
                  options: DictationLanguageMode.pickerOrder.map { ($0, $0.segment) },
                  selection: $selection)
    }
}

/// Pop-up button. The menu it opens is native.
struct PopUp<Value: Hashable>: View {
    let label: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @ViewState private var hovering = false

    private var current: String { options.first { $0.value == selection }?.title ?? "" }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: TD.controlRadius, style: .continuous)
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.value) { Text($0.title).tag($0.value) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 8) {
                Text(current).font(.row).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(TD.ink2)
            }
            .foregroundStyle(TD.ink)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(shape.fill(TD.fill))
            .overlay(shape.fill(Color.primary.opacity(hovering ? 0.05 : 0)).allowsHitTesting(false))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .accessibilityValue(current)
    }
}

/// Borderless icon with a real 28 pt hit area.
struct IconButton: View {
    let symbol: String
    let label: String
    var tint: Color = TD.ink2
    var action: () -> Void
    @ViewState private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(hovering && tint == TD.ink2 ? TD.ink : tint)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: TD.controlRadius, style: .continuous).fill(hovering && enabled ? TD.fill : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .animation(TD.quick, value: hovering)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct CopyButton: View {
    var action: () -> Void
    @ViewState private var copied = false
    @ViewState private var reset: Task<Void, Never>?

    var body: some View {
        IconButton(symbol: copied ? "checkmark" : "doc.on.doc", label: copied ? "Copied" : "Copy",
                   tint: copied ? TD.good : TD.ink2) {
            action()
            copied = true
            reset?.cancel()
            reset = Task {
                try? await Task.sleep(for: .seconds(1.4))
                if !Task.isCancelled { copied = false }
            }
        }
    }
}

struct StatusDot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true) }
}

// MARK: - Keycap

/// The chosen key as a small flat cap.
struct Keycap: View {
    let hotkey: HoldHotkey
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Text(hotkey.symbol).font(.system(size: 13, weight: .medium))
            .frame(width: 28, height: 28)
            .background(shape.fill(TD.fill))
            .overlay(shape.strokeBorder(TD.outline, lineWidth: 1))
            .accessibilityLabel(hotkey.spokenName)
    }
}

// MARK: - Mark

/// The app's mark: a voice arriving at a text caret. The icon and the menu bar draw the same shape.
struct Mark: View {
    var size: CGFloat = 18
    var caret: Color = TD.ink

    /// x offset, width and height on an 18-unit grid; the first bar is the caret.
    static let bars: [(x: CGFloat, width: CGFloat, height: CGFloat)] =
        [(-7, 1.5, 15.5), (-3.4, 1.8, 5.5), (0.1, 1.8, 11), (3.6, 1.8, 7.5), (7.1, 1.8, 4)]

    var body: some View {
        let unit = size / 18
        ZStack {
            ForEach(Self.bars.indices, id: \.self) { index in
                let bar = Self.bars[index]
                Capsule().fill(index == 0 ? caret : TD.ink)
                    .frame(width: bar.width * unit, height: bar.height * unit)
                    .offset(x: bar.x * unit)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
