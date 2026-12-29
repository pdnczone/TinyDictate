import AppKit

protocol DictationChoice: RawRepresentable, CaseIterable, Codable, Identifiable, Sendable where RawValue == String {
    var displayName: String { get }
}
extension DictationChoice {
    var id: String { rawValue }
}

enum DictationLanguageMode: String, DictationChoice {
    case persian = "fa", english = "en", autoFaEn = "auto"
    var displayName: String {
        switch self { case .persian: "فارسی"; case .english: "English"; case .autoFaEn: "خودکار · فارسی / English" }
    }
    var englishName: String {
        switch self { case .persian: "Persian"; case .english: "English"; case .autoFaEn: "Auto (Persian / English)" }
    }
    var shortBadge: String {
        switch self { case .persian: "FA"; case .english: "EN"; case .autoFaEn: "Auto" }
    }
}

enum HoldHotkey: String, DictationChoice {
    case leftControl, rightControl, rightOption, leftOption, fnKey, rightCommand
    private var key: (UInt16, NSEvent.ModifierFlags, String, String) {
        switch self {
        case .leftControl: (59, .control, "⌃", "Left Control")
        case .rightControl: (62, .control, "⌃", "Right Control")
        case .rightOption: (61, .option, "⌥", "Right Option")
        case .leftOption: (58, .option, "⌥", "Left Option")
        case .fnKey: (63, .function, "fn", "Function")
        case .rightCommand: (54, .command, "⌘", "Right Command")
        }
    }
    var keyCode: UInt16 { key.0 }
    var modifierFlag: NSEvent.ModifierFlags { key.1 }
    var symbol: String { key.2 }
    var displayName: String { key.3 }
    var shortName: String { self == .fnKey ? symbol : String(displayName.prefix(1)) + symbol }
}

enum TriggerMode: String, DictationChoice {
    case holdToTalk, doubleTapToggle, hybrid
    var displayName: String {
        switch self { case .holdToTalk: "Hold to talk"; case .doubleTapToggle: "Double-tap toggle"; case .hybrid: "Hybrid" }
    }
}
enum HUDPosition: String, DictationChoice {
    case bottomCenter, topCenter, nearCursor, hidden
    var displayName: String {
        switch self {
        case .bottomCenter: "Bottom center"
        case .topCenter: "Top center"
        case .nearCursor: "Near cursor"
        case .hidden: "Hidden"
        }
    }
}
enum HUDStyle: String, DictationChoice {
    case compact, expanded
    var displayName: String { rawValue.capitalized }
}
enum PasteMode: String, DictationChoice {
    case pasteAndRestoreClipboard, pasteKeepClipboard, copyOnly
    var displayName: String {
        switch self {
        case .pasteAndRestoreClipboard: "Paste and restore clipboard"
        case .pasteKeepClipboard: "Paste and keep on clipboard"
        case .copyOnly: "Copy only"
        }
    }
}
enum SoundOption: String, DictationChoice {
    case softChime, softTap, pop, purr, glass, ping, bottle, morse, blow, submarine, hero, tink, none

    var displayName: String {
        switch self {
        case .softChime: "نوای نرم (Soft Chime)"
        case .softTap: "کلیک نرم (Soft Tap)"
        case .pop: "Pop"
        case .purr: "Purr"
        case .glass: "Glass"
        case .ping: "Ping"
        case .bottle: "Bottle"
        case .morse: "Morse"
        case .blow: "Blow"
        case .submarine: "Submarine"
        case .hero: "Hero"
        case .tink: "Tink"
        case .none: "خاموش (Silent)"
        }
    }

    var systemSoundName: String? {
        switch self {
        case .softChime, .softTap, .none: nil
        case .pop: "Pop"
        case .purr: "Purr"
        case .glass: "Glass"
        case .ping: "Ping"
        case .bottle: "Bottle"
        case .morse: "Morse"
        case .blow: "Blow"
        case .submarine: "Submarine"
        case .hero: "Hero"
        case .tink: "Tink"
        }
    }
}

struct AudioInputDevice: Identifiable, Hashable, Codable, Sendable {
    var uid: String
    var name: String
    var isDefault: Bool
    var id: String { uid }
    static let systemDefault = Self(uid: "system_default", name: "System Default", isDefault: true)
}

struct CustomWordEntry: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var term: String
    var replacement = ""
}
struct TranscriptEntry: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var text: String
    var language: String
    var timestamp = Date()
    var audioDurationSec: Double
    var transcribeMs: Int
    var wordCount: Int
    var appName: String
}
struct ModelFileStatus: Identifiable, Hashable, Sendable {
    var id: String { filename }
    var name: String
    var filename: String
    var sizeBytes: Int64
    var isPresent: Bool
    var description: String
}
struct DictationStats: Sendable {
    var totalSessions: Int
    var totalWords: Int
    var totalAudioSeconds: Double
    var averageRealtimeFactor: Double
    var averageSpeedMultiplier: Double {
        averageRealtimeFactor > 0 ? 1.0 / averageRealtimeFactor : 0
    }
}
enum MouseButtonName {
    static let f20TriggerID = 100

    static let presets: [(value: Int?, title: String)] = [
        (nil, "Off"),
        (f20TriggerID, "Mouse DPI (F20)"),
        (2, "Middle Click"),
        (3, "Side Back (Button 4)"),
        (4, "Side Forward (Button 5)"),
        (5, "Extra (Button 6)")
    ]

    static func title(for button: Int?) -> String {
        guard let button else { return "Off" }
        switch button {
        case f20TriggerID: return "Mouse DPI (F20)"
        case 2: return "Middle Click"
        case 3: return "Side Back (Button 4)"
        case 4: return "Side Forward (Button 5)"
        default: return "Mouse Button \(button + 1)"
        }
    }
}

struct DictationSettings: Codable, Equatable, Sendable {
    var languageMode: DictationLanguageMode = .persian
    var hotkey: HoldHotkey = .leftControl
    var mouseButton: Int? = nil
    var triggerMode: TriggerMode = .hybrid
    var selectedMicUID = AudioInputDevice.systemDefault.uid
    var hudPosition: HUDPosition = .bottomCenter
    var hudStyle: HUDStyle = .expanded
    var liveStreamingPreview = true
    var pasteMode: PasteMode = .pasteAndRestoreClipboard
    var startSound: SoundOption = .softChime
    var stopSound: SoundOption = .softChime
    var soundVolume: Double = 0.45
    var beamWidth = 4
    var threadCount = 4
    var saveHistory = true
    var persianCleanup = true
    var customWords = [
        CustomWordEntry(term: "تیتری کد", replacement: "T3 Code"),
        CustomWordEntry(term: "تیتریکود", replacement: "T3 Code"),
        CustomWordEntry(term: "گیت‌هاب", replacement: "GitHub"),
        CustomWordEntry(term: "ترنسکایپ", replacement: "ترنسکرایب")
    ]
}

enum DictationState: Equatable, Sendable {
    case idle
    case listening(level: Float, bands: [Float], liveText: String, elapsed: TimeInterval, handsFree: Bool)
    case transcribing
    case done(text: String, transcribeMs: Int)
    case error(String)
}
@MainActor protocol HUDPresenting: AnyObject {
    func update(state: DictationState, settings: DictationSettings)
    func showPreviewSample(settings: DictationSettings)
}
