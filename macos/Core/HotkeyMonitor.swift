import AppKit

@MainActor final class HotkeyMonitor {
    var hotkey: HoldHotkey = .leftControl
    var mouseButton: Int? = nil
    var triggerMode: TriggerMode = .hybrid
    var onStart: ((Bool) -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    var isCapturingMouseButton = false {
        didSet {
            guard isCapturingMouseButton != oldValue else { return }
            reinstallMouseTap()
        }
    }
    var onCapturedMouseButton: ((Int) -> Void)?

    private var global, local: Any?
    private var mouseTap: CFMachPort?
    private var mouseRunLoopSource: CFRunLoopSource?
    private var isStarted = false

    private var pending: Task<Void, Never>?
    private var pressedAt, firstRelease: TimeInterval?
    private var holding = false
    private var locked = false
    private var activeSource: TriggerSource?

    private enum TriggerSource: Equatable {
        case keyboard
        case mouse(Int)
    }

    func start() {
        isStarted = true
        reset()
        reinstall()
    }

    // Regranting Accessibility must not swallow a pending release or unlock a session.
    func reinstall() {
        removeKeyboardMonitors()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
        reinstallMouseTap()
    }

    private func removeKeyboardMonitors() {
        if let global { NSEvent.removeMonitor(global) }
        if let local { NSEvent.removeMonitor(local) }
        global = nil
        local = nil
    }

    private func removeMouseTap() {
        if let source = mouseRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            mouseRunLoopSource = nil
        }
        if let tap = mouseTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            mouseTap = nil
        }
    }

    private func reinstallMouseTap() {
        removeMouseTap()
        guard isStarted, (mouseButton != nil || isCapturingMouseButton) else { return }
        guard AXIsProcessTrusted() else { return }

        var eventsMask: CGEventMask =
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue)
        if mouseButton == MouseButtonName.f20TriggerID || isCapturingMouseButton {
            eventsMask |= (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        }

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventsMask,
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                return MainActor.assumeIsolated {
                    monitor.handleMouseTap(type: type, event: event)
                }
            },
            userInfo: userInfo
        ) else { return }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        mouseTap = tap
        mouseRunLoopSource = source
    }

    private func handleMouseTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = mouseTap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown || type == .keyUp {
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            guard keyCode == 90 else { return Unmanaged.passUnretained(event) } // kVK_F20
            if isCapturingMouseButton {
                if type == .keyDown {
                    isCapturingMouseButton = false
                    onCapturedMouseButton?(MouseButtonName.f20TriggerID)
                }
                return nil
            }
            guard mouseButton == MouseButtonName.f20TriggerID else {
                return Unmanaged.passUnretained(event)
            }
            if type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
                return nil
            }
            let now = ProcessInfo.processInfo.systemUptime
            if type == .keyDown {
                handlePress(source: .mouse(MouseButtonName.f20TriggerID), now: now)
            } else {
                handleRelease(source: .mouse(MouseButtonName.f20TriggerID), now: now)
            }
            return nil
        }

        let button = Int(event.getIntegerValueField(.mouseEventButtonNumber))
        guard button >= 2 else { return Unmanaged.passUnretained(event) }

        if isCapturingMouseButton {
            if type == .otherMouseDown {
                isCapturingMouseButton = false
                onCapturedMouseButton?(button)
            }
            return nil
        }

        guard let target = mouseButton, button == target else {
            return Unmanaged.passUnretained(event)
        }

        let now = ProcessInfo.processInfo.systemUptime
        if type == .otherMouseDown {
            handlePress(source: .mouse(button), now: now)
        } else if type == .otherMouseUp {
            handleRelease(source: .mouse(button), now: now)
        }
        // Swallow the configured side/middle mouse button so it won't trigger Back/Forward.
        return nil
    }

    func stop() {
        isStarted = false
        isCapturingMouseButton = false
        removeKeyboardMonitors()
        removeMouseTap()
        reset()
    }

    func reset(handsFree: Bool = false) {
        pending?.cancel()
        pending = nil
        pressedAt = nil
        firstRelease = nil
        holding = false
        locked = handsFree
        activeSource = nil
    }

    private func interrupt() {
        let active = holding || locked
        reset()
        if active { onCancel?() }
    }

    private func handlePress(source: TriggerSource, now: TimeInterval) {
        guard pressedAt == nil else { return }
        pressedAt = now
        activeSource = source
        if let last = firstRelease, now - last >= 0.380 { firstRelease = nil }
        guard !locked, triggerMode != .doubleTapToggle else { return }
        // Reserve the second press for a tap until the 250 ms tap window closes.
        let delay: Int
        if firstRelease != nil {
            delay = 250
        } else if case .mouse = source {
            // Side mouse buttons are dedicated triggers, so start almost immediately.
            delay = triggerMode == .hybrid ? 140 : 80
        } else {
            delay = triggerMode == .hybrid ? 160 : 140
        }
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, self.pressedAt == now, self.activeSource == source else { return }
            self.holding = true
            self.onStart?(false)
        }
    }

    private func handleRelease(source: TriggerSource, now: TimeInterval) {
        guard let down = pressedAt, activeSource == source else { return }
        pressedAt = nil
        activeSource = nil
        pending?.cancel()
        let quick = now - down < 0.250
        if locked {
            if quick { reset(); onStop?() }
        } else if triggerMode != .holdToTalk && quick {
            if firstRelease != nil {
                reset(handsFree: true)
                onStart?(true)
            } else {
                let tentativeHold = holding
                reset()
                // A 140–250 ms press is both a completed hold and a possible first tap.
                if tentativeHold { onStop?() }
                firstRelease = now
            }
        } else {
            let wasHolding = holding
            reset()
            if wasHolding { onStop?() }
        }
    }

    func handle(_ event: NSEvent) {
        if event.type == .keyDown {
            if mouseButton == MouseButtonName.f20TriggerID && event.keyCode == 90 { return }
            if !locked || event.keyCode == 53 { interrupt() }
            else { pressedAt = nil; activeSource = nil }
            return
        }
        // Ignore keyboard modifier changes while a mouse button is actively held.
        if case .mouse = activeSource { return }

        let modifiers = event.modifierFlags.intersection([.control, .option, .command, .shift, .function])
        guard event.keyCode == hotkey.keyCode, modifiers.subtracting(hotkey.modifierFlag).isEmpty else {
            if !locked { interrupt() } else { pressedAt = nil; activeSource = nil }
            return
        }
        let now = event.timestamp
        if modifiers.contains(hotkey.modifierFlag) {
            handlePress(source: .keyboard, now: now)
        } else {
            handleRelease(source: .keyboard, now: now)
        }
    }
}
