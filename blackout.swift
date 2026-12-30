// Turns everything black with the lid open, and back, with one press.
// The displays stay on and only show black, so agents still see the desktop.

import AppKit
import Carbon
import IOKit.hidsystem
import IOKit.pwr_mgt

// MARK: - Going dark and back

final class Blackout {
    /// What going dark changes on this Mac. The tests replace it.
    struct Controls {
        /// Starts ignoring the keyboard, mouse and trackpad, if this is turned on
        /// and macOS allows it. Repeated while dark, to repair it if it stopped.
        var blockInput: () -> Void
        var allowInput: () -> Void
        /// Repeated while dark, because macOS and other apps can undo it.
        var paintBlack: () -> Void
        var unpaint: () -> Void
        /// Asking monitors is slow, so that only happens when going dark or when
        /// the displays change.
        var lightsOff: (_ monitorsToo: Bool) -> Void
        var lightsBack: () -> Void
        var setMuted: (Bool) -> Void
        var keepAwake: (Bool) -> Void
    }

    private let controls: Controls
    private(set) var isDark = false

    init(controls: Controls) {
        self.controls = controls
    }

    func start() {
        guard !isDark else { return }
        isDark = true
        controls.blockInput()
        controls.paintBlack()
        controls.keepAwake(true)
        controls.setMuted(true)
        controls.lightsOff(true)
    }

    func end() {
        guard isDark else { return }
        isDark = false
        controls.allowInput()
        controls.unpaint()
        controls.lightsBack()
        controls.setMuted(false)
        controls.keepAwake(false)
    }

    /// Runs every second while dark, and when the displays change.
    func refresh(displaysChanged: Bool = false) {
        guard isDark else { return }
        controls.blockInput()
        controls.paintBlack()
        controls.lightsOff(displaysChanged)
    }
}

// MARK: - Backlights

/// Turns backlights off and puts them back. The levels are kept in a file, so
/// they also come back after a crash, or when an unplugged monitor returns.
final class Lights {
    /// Brightness by light, such as "screen" or "keyboard".
    typealias Levels = [String: Double]

    private let read: (_ monitorsToo: Bool) -> Levels
    /// Returns the lights that took their new level.
    private let set: (Levels) -> Set<String>
    private let file: URL

    init(read: @escaping (Bool) -> Levels, set: @escaping (Levels) -> Set<String>, file: URL) {
        self.read = read
        self.set = set
        self.file = file
    }

    func off(monitorsToo: Bool = true) {
        let lit = read(monitorsToo).filter { $0.value > 0 }
        guard !lit.isEmpty else { return }
        // A level saved earlier is the original one. Automatic brightness may
        // have raised it from zero since.
        let levels = saved().merging(lit) { original, _ in original }
        guard save(levels) else { return }
        _ = set(lit.mapValues { _ in 0 })
    }

    func back() {
        let levels = saved()
        guard !levels.isEmpty else { return }
        let done = set(levels)
        _ = save(levels.filter { !done.contains($0.key) })
    }

    private func saved() -> Levels {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode(Levels.self, from: data)) ?? [:]
    }

    private func save(_ levels: Levels) -> Bool {
        if levels.isEmpty {
            try? FileManager.default.removeItem(at: file)
            return true
        }
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(levels).write(to: file, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Input

/// Ignores the physical keyboard, mouse and trackpad. Clicks and keys sent by
/// software, such as an agent or a remote desktop, still work.
final class InputBlocker {
    static let shortcutKey = Int64(kVK_ANSI_B)
    private static let modifiers: CGEventFlags = [
        .maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn,
    ]

    private let onPress: () -> Void
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var held: CGEventFlags = []

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
    }

    /// Whether macOS allows this. Being trusted is not enough since macOS 27.3,
    /// where that can be limited to some apps, so try it.
    static var isAllowed: Bool {
        // Trying it without being trusted could show a prompt every time.
        guard AXIsProcessTrusted(),
            let tap = CGEvent.tapCreate(
                tap: .cghidEventTap, place: .tailAppendEventTap, options: .defaultTap, eventsOfInterest: 0,
                callback: { _, _, event, _ in Unmanaged.passUnretained(event) }, userInfo: nil)
        else { return false }
        CFMachPortInvalidate(tap)
        return true
    }

    /// Returns false when macOS doesn't allow it.
    @discardableResult
    func start() -> Bool {
        guard AXIsProcessTrusted() else {
            stop()
            return false
        }
        if let tap = tap {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            if CGEvent.tapIsEnabled(tap: tap) { return true }
            stop()
        }
        held = CGEventSource.flagsState(.hidSystemState)
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: CGEventMask.max,
            callback: { _, type, event, context in
                let blocker = Unmanaged<InputBlocker>.fromOpaque(context!).takeUnretainedValue()
                return blocker.passes(type, event) ? Unmanaged.passUnretained(event) : nil
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let source = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap = tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
    }

    func passes(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        default:
            break
        }
        // Only events from hardware have no sender.
        guard event.getIntegerValueField(.eventSourceUnixProcessID) == 0 else { return true }
        // Not in the list of types, but the power button is one of these.
        if type.rawValue == NSEvent.EventType.systemDefined.rawValue {
            if PowerButton.isPress(event) { onPress() }
            return false
        }
        switch type {
        case .keyDown:
            if Self.isShortcut(event) { onPress() }
            return false
        // Let go of anything that was held when it went dark. Otherwise macOS
        // would think Command is still down while an agent clicks.
        case .keyUp, .leftMouseUp, .rightMouseUp, .otherMouseUp:
            return true
        case .flagsChanged:
            let now = event.flags.intersection(Self.modifiers)
            let before = held.intersection(Self.modifiers)
            held = now
            return now != before && now.isSubset(of: before)
        default:
            return false
        }
    }

    private static func isShortcut(_ event: CGEvent) -> Bool {
        event.getIntegerValueField(.keyboardEventAutorepeat) == 0
            && event.getIntegerValueField(.keyboardEventKeycode) == shortcutKey
            && event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
                == [.maskCommand, .maskControl, .maskAlternate]
    }
}

/// A tap of the power button (Touch ID). It normally locks the screen, unless an app
/// says it is waiting for a fingerprint, so this says so while it runs. Fingerprints,
/// locking the screen another way and holding the button to force the Mac off all
/// still work.
final class PowerButton {
    private typealias Call = @convention(c) () -> Int32
    private static let library = "/System/Library/PrivateFrameworks/login.framework/login"
    private static let keepUnlocked: Call? = Backlights.function("SACAssertScreenLockViaTouchIDBlocked", in: library)
    private static let allowLock: Call? = Backlights.function("SACRemoveAssertScreenLockViaTouchIDBlocked", in: library)

    private let onPress: () -> Void
    private let queue = DispatchQueue(label: "power-button", qos: .utility)
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var counter: Timer?
    private var renewal: Timer?

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
    }

    func take() {
        renew()
        // macOS forgets it after a minute, also when this program crashes.
        renewal = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [unowned self] _ in renew() }
    }

    /// Also call this when the permission may have changed.
    func renew() {
        queue.async { _ = Self.keepUnlocked?() }
        if listen() {
            counter?.invalidate()
            counter = nil
        } else if counter == nil {
            count()
        }
    }

    func giveBack() {
        renewal?.invalidate()
        queue.sync { _ = Self.allowLock?() }
    }

    static func isPress(_ event: CGEvent) -> Bool {
        guard let event = NSEvent(cgEvent: event) else { return false }
        return event.type == .systemDefined && event.subtype.rawValue == NX_SUBTYPE_MENU
    }

    /// Gets the button's own event, which needs the same permission as `InputBlocker`.
    private func listen() -> Bool {
        if let tap = tap {
            if !CGEvent.tapIsEnabled(tap: tap) { CGEvent.tapEnable(tap: tap, enable: true) }
            if CGEvent.tapIsEnabled(tap: tap) { return true }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            CFMachPortInvalidate(tap)
            self.tap = nil
        }
        guard AXIsProcessTrusted(),
            let tap = CGEvent.tapCreate(
                tap: .cghidEventTap, place: .tailAppendEventTap, options: .listenOnly,
                eventsOfInterest: 1 << CGEventMask(NSEvent.EventType.systemDefined.rawValue),
                callback: { _, _, event, context in
                    if PowerButton.isPress(event) {
                        Unmanaged<PowerButton>.fromOpaque(context!).takeUnretainedValue().onPress()
                    }
                    return Unmanaged.passUnretained(event)
                },
                userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        guard CGEvent.tapIsEnabled(tap: tap) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    /// Without the permission, watch how often the button of an Apple Silicon Mac
    /// went down or up. The driver counts that.
    private func count() {
        guard let driver = Self.driver, var last = Self.changes(driver) else { return }
        counter = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [unowned self] _ in
            guard let changes = Self.changes(driver), changes != last else { return }
            // Every second change is a release.
            if changes / 2 > last / 2 { onPress() }
            last = changes
        }
        counter?.tolerance = 0.05
    }

    private static let driver: io_registry_entry_t? = {
        let buttons = IOServiceGetMatchingService(0, IOServiceMatching("AppleM68Buttons"))
        guard buttons != 0 else { return nil }
        defer { IOObjectRelease(buttons) }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(buttons, kIOServicePlane, &children) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(children) }
        while case let child = IOIteratorNext(children), child != 0 {
            if changes(child) != nil { return child }
            IOObjectRelease(child)
        }
        return nil
    }()

    private static func changes(_ driver: io_registry_entry_t) -> Int? {
        let state = IORegistryEntryCreateCFProperty(driver, "DebugState" as CFString, nil, 0)?.takeRetainedValue()
        return (state as? [String: Any])?["EnqueueEventCount"] as? Int
    }
}

// MARK: - Displays and lights of this Mac

enum Painter {
    /// Displays show black, but screenshots and remote desktops still get the real
    /// picture. macOS undoes this by itself if this program stops.
    static func paintBlack() {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &displays, &count) == .success else { return }
        for display in displays.prefix(Int(count)) {
            CGSetDisplayTransferByFormula(display, 0, 0, 1, 0, 0, 1, 0, 0, 1)
        }
    }

    static func unpaint() {
        CGDisplayRestoreColorSyncSettings()
    }
}

/// Apple has no public way to change these lights. Each one is looked up when it
/// is needed and skipped if this Mac or macOS version doesn't have it.
enum Backlights {
    static func read(monitorsToo: Bool) -> Lights.Levels {
        var levels = Lights.Levels()
        if let level = Screen.level { levels["screen"] = level }
        if let level = Keyboard.level { levels["keyboard"] = level }
        guard monitorsToo else { return levels }
        for monitor in Monitor.connected() {
            if let level = monitor.level { levels[monitor.name] = level }
        }
        return levels
    }

    static func set(_ levels: Lights.Levels) -> Set<String> {
        var done = Set<String>()
        if let level = levels["screen"], Screen.set(level) { done.insert("screen") }
        if let level = levels["keyboard"], Keyboard.set(level) { done.insert("keyboard") }
        guard levels.keys.contains(where: { $0.hasPrefix(Monitor.prefix) }) else { return done }
        for monitor in Monitor.connected() {
            if let level = levels[monitor.name], monitor.set(level) { done.insert(monitor.name) }
        }
        return done
    }

    static func function<T>(_ name: String, in library: String) -> T? {
        guard let handle = dlopen(library, RTLD_NOW), let symbol = dlsym(handle, name) else { return nil }
        return unsafeBitCast(symbol, to: T.self)
    }
}

private enum Screen {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private static let library = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    private static let getBrightness: Get? = Backlights.function("DisplayServicesGetBrightness", in: library)
    private static let setBrightness: Set? = Backlights.function("DisplayServicesSetBrightness", in: library)

    private static var display: CGDirectDisplayID? {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &displays, &count) == .success else { return nil }
        return displays.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    static var level: Double? {
        var level: Float = 0
        guard let display = display, let get = getBrightness, get(display, &level) == 0 else { return nil }
        return Double(level)
    }

    static func set(_ level: Double) -> Bool {
        guard let display = display, let set = setBrightness else { return false }
        return set(display, Float(level)) == 0
    }
}

private enum Keyboard {
    private typealias Get = @convention(c) (NSObject, Selector, UInt64) -> Float
    private typealias Set = @convention(c) (NSObject, Selector, Float, UInt64) -> Bool
    private static let getBrightness = NSSelectorFromString("brightnessForKeyboard:")
    private static let setBrightness = NSSelectorFromString("setBrightness:forKeyboard:")
    private static let ids = NSSelectorFromString("copyKeyboardBacklightIDs")

    private static let light: (client: NSObject, id: UInt64)? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        guard let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
        let client = type.init()
        guard client.responds(to: getBrightness), client.responds(to: setBrightness), client.responds(to: ids),
            let id = (client.perform(ids)?.takeRetainedValue() as? [NSNumber])?.first
        else { return nil }
        return (client, id.uint64Value)
    }()

    static var level: Double? {
        guard let light = light else { return nil }
        let method = unsafeBitCast(light.client.method(for: getBrightness), to: Get.self)
        return Double(method(light.client, getBrightness, light.id))
    }

    static func set(_ level: Double) -> Bool {
        guard let light = light else { return false }
        let method = unsafeBitCast(light.client.method(for: setBrightness), to: Set.self)
        return method(light.client, setBrightness, Float(level), light.id)
    }
}

/// An external monitor's own brightness, over DDC/CI. Apple Silicon only, and
/// not every monitor, adapter or dock supports it. The others still turn black,
/// but their backlight stays on.
private struct Monitor {
    static let prefix = "monitor "
    let name: String
    private let service: CFTypeRef

    private typealias Create = @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>?
    private typealias Transfer = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32
    private typealias CopyEDID = @convention(c) (CFTypeRef, UnsafeMutablePointer<Unmanaged<CFData>?>) -> Int32
    private static let library = "/System/Library/Frameworks/IOKit.framework/IOKit"
    private static let create: Create? = Backlights.function("IOAVServiceCreateWithService", in: library)
    private static let read: Transfer? = Backlights.function("IOAVServiceReadI2C", in: library)
    private static let write: Transfer? = Backlights.function("IOAVServiceWriteI2C", in: library)
    private static let copyEDID: CopyEDID? = Backlights.function("IOAVServiceCopyEDID", in: library)

    static func connected() -> [Monitor] {
        var iterator: io_iterator_t = 0
        guard let create = create,
            IOServiceGetMatchingServices(0, IOServiceMatching("DCPAVServiceProxy"), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }
        var monitors: [Monitor] = []
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, nil, 0)?.takeRetainedValue()
            guard location as? String == "External", let service = create(nil, entry)?.takeRetainedValue(),
                let id = identity(of: service)
            else { continue }
            monitors.append(Monitor(name: prefix + id, service: service))
        }
        return monitors
    }

    /// Maker, model, serial number and date, from the monitor itself. Its saved
    /// brightness must find it again in another port.
    private static func identity(of service: CFTypeRef) -> String? {
        var edid: Unmanaged<CFData>?
        guard let copyEDID = copyEDID, copyEDID(service, &edid) == 0,
            let data = edid?.takeRetainedValue() as Data?, data.count >= 18
        else { return nil }
        return data[8..<18].map { String(format: "%02x", $0) }.joined()
    }

    var level: Double? {
        // Monitors often miss a request.
        for _ in 0..<3 {
            var reply = [UInt8](repeating: 0, count: 11)
            guard send([0x01, 0x10]) else { continue }
            usleep(50_000)
            guard Self.read?(service, 0x37, 0x51, &reply, UInt32(reply.count)) == 0,
                reply.starts(with: [0x6E, 0x88, 0x02, 0x00, 0x10]), reply.reduce(0x50, ^) == 0
            else { continue }
            return Double(Int(reply[8]) << 8 | Int(reply[9]))
        }
        return nil
    }

    func set(_ level: Double) -> Bool {
        let value = UInt16(level)
        // They don't confirm this either, so read it back.
        for _ in 0..<3 {
            _ = send([0x03, 0x10, UInt8(value >> 8), UInt8(value & 0xFF)])
            usleep(50_000)
            if self.level == level { return true }
        }
        return false
    }

    private func send(_ message: [UInt8]) -> Bool {
        var packet = [UInt8(0x80 | message.count)] + message
        packet.append(packet.reduce(0x6E ^ 0x51, ^))
        return Self.write?(service, 0x37, 0x51, &packet, UInt32(packet.count)) == 0
    }
}

// MARK: - Running it

/// Connects the power button, the shortcut and `mac24x7 dark` to the blackout.
/// Everything here runs on the main thread, except the slow lights and sound.
final class BlackoutController {
    private let folder: URL
    private let ignoresInput: Bool
    private let soundQueue: DispatchQueue
    private let setMuted: (Bool) -> Void
    private let lightsQueue = DispatchQueue(label: "lights")
    private lazy var lights = Lights(
        read: Backlights.read(monitorsToo:), set: Backlights.set, file: folder.appendingPathComponent("lights"))
    private lazy var input = InputBlocker { [weak self] in
        DispatchQueue.main.async { self?.press() }
    }
    private lazy var blackout = Blackout(
        controls: Blackout.Controls(
            blockInput: { [unowned self] in if ignoresInput { input.start() } },
            allowInput: { [unowned self] in input.stop() },
            paintBlack: Painter.paintBlack,
            unpaint: Painter.unpaint,
            lightsOff: { [unowned self] all in lightsQueue.async { self.lights.off(monitorsToo: all) } },
            lightsBack: { [unowned self] in lightsQueue.async { self.lights.back() } },
            setMuted: { [unowned self] muted in soundQueue.async { self.setMuted(muted) } },
            keepAwake: { [unowned self] in keepAwake($0) }))
    private var timer: Timer?
    private var awake: IOPMAssertionID?
    private var lastPress = Date.distantPast
    private var lastWake = Date.distantPast
    private lazy var button = PowerButton { [weak self] in
        DispatchQueue.main.async { self?.press() }
    }
    private var signals: [DispatchSourceSignal] = []
    private(set) var state = ""

    init(folder: URL, ignoresInput: Bool, soundQueue: DispatchQueue, setMuted: @escaping (Bool) -> Void) {
        self.folder = folder
        self.ignoresInput = ignoresInput
        self.soundQueue = soundQueue
        self.setMuted = setMuted
    }

    func run() {
        // After a crash, the lights may still be off.
        lightsQueue.async { self.lights.back() }
        button.take()
        registerShortcut()
        observe()
        on(SIGUSR1) { self.start() }
        on(SIGUSR2) { self.end() }
        on(SIGTERM) {
            self.end()
            self.button.giveBack()
            self.lightsQueue.sync {}
            self.soundQueue.sync {}
            try? FileManager.default.removeItem(at: self.stateFile)
            exit(0)
        }
        if ignoresInput { askForPermission() }
        writeState()
    }

    func lidOpened() {
        end()
    }

    private func press() {
        // The same press can arrive twice, from macOS and from `InputBlocker`.
        guard Date().timeIntervalSince(lastPress) > 0.3 else { return }
        lastPress = Date()
        if blackout.isDark { return end() }
        // Pressed to wake a sleeping display or to unlock, not to turn it black.
        guard CGDisplayIsAsleep(CGMainDisplayID()) == 0, !Self.isLocked, Date().timeIntervalSince(lastWake) > 2
        else { return }
        start()
    }

    private static var isLocked: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    func start() {
        blackout.start()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [unowned self] _ in blackout.refresh() }
        writeState()
    }

    private func end() {
        blackout.end()
        timer?.invalidate()
        timer = nil
        writeState()
    }

    /// Up to macOS 27.2 this shows a prompt. Newer versions show nothing, but list
    /// this program as recently requested in System Settings. macOS doesn't
    /// reliably say when it was allowed, so look until then.
    private func askForPermission() {
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        AXIsProcessTrustedWithOptions(prompt)
        guard !InputBlocker.isAllowed else { return }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { timer in
            guard InputBlocker.isAllowed else { return }
            timer.invalidate()
            self.button.renew()
            self.writeState()
        }
    }

    private func keepAwake(_ on: Bool) {
        if let id = awake {
            IOPMAssertionRelease(id)
            awake = nil
        }
        guard on else { return }
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "mac24x7 dark" as CFString, &id)
        if result == kIOReturnSuccess { awake = id }
    }

    // mac24x7 and the app read this file: ready or dark, and needs-permission
    // after it when input should be ignored but macOS doesn't allow that yet.
    private var stateFile: URL { folder.appendingPathComponent("button-state") }

    private func writeState() {
        state = blackout.isDark ? "dark" : "ready"
        if ignoresInput, !InputBlocker.isAllowed { state += " needs-permission" }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data("\(state)\n".utf8).write(to: stateFile, options: .atomic)
    }

    private func on(_ number: Int32, _ action: @escaping () -> Void) {
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
        source.setEventHandler(handler: action)
        source.activate()
        signals.append(source)
    }

    /// A shortcut needs no permission and sees nothing else that is typed. While
    /// dark, `InputBlocker` gets the keys first.
    private func registerShortcut() {
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, context in
                Unmanaged<BlackoutController>.fromOpaque(context!).takeUnretainedValue().press()
                return noErr
            }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), nil)
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(InputBlocker.shortcutKey), UInt32(controlKey | optionKey | cmdKey),
            EventHotKeyID(signature: 0x3234_7837, id: 1), GetApplicationEventTarget(), 0, &reference)
        if status != noErr {
            FileHandle.standardError.write(Data("Control-Option-Command-B is in use by another app\n".utf8))
        }
    }

    private func observe() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            self.lastWake = Date()
            self.button.renew()
            self.displaysChanged()
        }
        // The button and the shortcut don't work on the lock screen or in another
        // account, so never leave those black.
        workspace.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { _ in
            self.end()
        }
        let system = DistributedNotificationCenter.default()
        system.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            self.end()
        }
        system.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in
            self.lastWake = Date()
        }
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { _ in self.displaysChanged() }
    }

    private func displaysChanged() {
        if blackout.isDark {
            blackout.refresh(displaysChanged: true)
        } else {
            // A monitor that was unplugged in the dark gets its brightness back.
            lightsQueue.async { self.lights.back() }
        }
    }
}
