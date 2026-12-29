import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, audio, hud, dictionary, history, models
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: "General"
        case .audio: "Audio & Sounds"
        case .hud: "Floating Widget"
        case .dictionary: "Dictionary"
        case .history: "History"
        case .models: "Models & Engine"
        }
    }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .audio: "speaker.wave.2"
        case .hud: "capsule"
        case .dictionary: "character.book.closed"
        case .history: "clock"
        case .models: "cpu"
        }
    }
}

@MainActor final class SettingsRouter: ObservableObject {
    /// Reopens on the pane the user left, as the HIG asks of settings windows.
    @Published var tab: SettingsTab = UserDefaults.standard.string(forKey: "settingsTab").flatMap(SettingsTab.init) ?? .general {
        didSet { UserDefaults.standard.set(tab.rawValue, forKey: "settingsTab") }
    }
}

@MainActor final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let controller: DictationController
    private let router = SettingsRouter()
    private(set) var window: NSWindow?
    var onClose: (() -> Void)?

    init(controller: DictationController) {
        self.controller = controller
        super.init()
    }

    func show(_ tab: SettingsTab? = nil) {
        if let tab { router.tab = tab }
        controller.refreshPermissions()
        controller.refreshInputDevices()
        controller.refreshModelFiles()
        let isNew = self.window == nil
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // AppKit would otherwise put a caret in the first field it finds.
        if isNew { DispatchQueue.main.async { window.makeFirstResponder(nil) } }
    }

    func makeWindow() -> NSWindow {
        let size = NSSize(width: 780, height: 560)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        let host = NSHostingController(rootView: SettingsRootView(controller: controller, router: router))
        host.sizingOptions = []
        window.contentViewController = host
        window.title = "TinyDictate Settings"
        // An empty unified toolbar drops the traffic lights onto the title's center line.
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.minSize = NSSize(width: 720, height: 500)
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("TinyDictateSettings")
        return window
    }

    func windowDidBecomeKey(_ notification: Notification) { controller.refreshPermissions() }

    func windowWillClose(_ notification: Notification) {
        controller.stopMicTest()
        // Drop the view tree: a hidden window should not redraw on every audio frame.
        window?.delegate = nil
        window = nil
        onClose?()
    }
}

// MARK: - Shell

struct SettingsRootView: View {
    @ObservedObject var controller: DictationController
    @ObservedObject var router: SettingsRouter
    static let headerHeight: CGFloat = 52

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(router: router).frame(width: 200)
            Rectangle().fill(TD.hairline).frame(width: 1)
            VStack(spacing: 0) {
                Text(router.tab.title)
                    .font(.heading)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PaneScroll<EmptyView>.margin + TD.gutter)
                    .frame(height: Self.headerHeight)
                    .allowsHitTesting(false)
                pane.id(router.tab)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(TD.canvas)
        }
        .ignoresSafeArea()
        .appChrome()
    }

    @ViewBuilder private var pane: some View {
        switch router.tab {
        case .general: GeneralPane(controller: controller)
        case .audio: AudioPane(controller: controller)
        case .hud: HUDPane(controller: controller)
        case .dictionary: DictionaryPane(controller: controller)
        case .history: HistoryPane(controller: controller)
        case .models: ModelsPane(controller: controller)
        }
    }
}

private struct SettingsSidebar: View {
    @ObservedObject var router: SettingsRouter

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(SettingsTab.allCases.enumerated()), id: \.element) { index, tab in
                NavRow(tab: tab, selected: router.tab == tab) { router.tab = tab }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .help("⌘\(index + 1)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, SettingsRootView.headerHeight)
        .frame(maxHeight: .infinity)
        .background(TD.sidebar)
    }
}

private struct NavRow: View {
    let tab: SettingsTab
    let selected: Bool
    let action: () -> Void
    @ViewState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 14))
                    .foregroundStyle(selected ? TD.accent : TD.ink2)
                    .frame(width: 20)
                Text(tab.title).font(selected ? .rowStrong : .row)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(selected ? 0.09 : hovering ? 0.04 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - Pane scaffolding

struct PaneScroll<Content: View>: View {
    static var margin: CGFloat { 24 }
    @ViewBuilder let content: Content
    @ViewState private var scrolled = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .padding(.horizontal, Self.margin)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: OffsetKey.self, value: proxy.frame(in: .named("pane")).minY)
                })
        }
        // With a mouse attached macOS reserves a gutter for the bar, which would push the content off
        // the title's edge. The cut-off row at the bottom already says there is more.
        .scrollIndicators(.never)
        .coordinateSpace(name: "pane")
        .onPreferenceChange(OffsetKey.self) { offset in
            let next = offset < -4
            if next != scrolled { scrolled = next }
        }
        // As in System Settings, the line under the title appears only once content slides beneath it.
        .overlay(alignment: .top) { Hairline(inset: 0).opacity(scrolled ? 1 : 0) }
    }
}
private struct OffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct EmptyNote: View {
    let title: String
    let detail: String
    var body: some View {
        VStack(spacing: 4) {
            Text(title).font(.rowStrong)
            Text(detail).font(.note).foregroundStyle(TD.ink2)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, TD.gutter)
    }
}
