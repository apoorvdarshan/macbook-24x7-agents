// Turns the display off the moment the lid closes. Needed because with system
// sleep disabled (pmset disablesleep 1), macOS no longer blanks the screen on
// lid close by itself. Can also make the power button turn everything black:
// see blackout.swift, and menubar.swift for the optional menu bar icon.

import AppKit
import CoreAudio
import CoreGraphics
import Foundation
import IOKit

/// What the watcher reads and changes on this Mac. The tests replace it.
struct Mac {
    /// nil when macOS doesn't say.
    var lidIsClosed: () -> Bool?
    /// Time since the last keyboard or pointer event.
    var secondsSinceInput: () -> Double?
    /// Whether any display is on. nil when macOS doesn't say.
    var displayIsOn: () -> Bool?
    var blankDisplay: () -> Void
    /// nil when the current output has no mute control, like many HDMI displays.
    var isMuted: () -> Bool?
    /// Returns whether macOS accepted the change.
    var setMuted: (Bool) -> Bool
}

final class Watcher {
    /// What to do about the lid and the sound.
    struct Options {
        var blankWhenClosed = true
        var keepDisplaysOff = false
        var muteWhenClosed = false
        /// Set when the power button can turn everything black.
        var muteWhenDark = false
    }

    /// Everything is black with the lid open. Muting for this and for a closed
    /// lid shares one saved state, so neither can restore the other's mute.
    var isDark = false
    var lidOpened: () -> Void = {}

    private let mac: Mac
    private let options: Options
    private let muteStateFile: URL
    private var wasClosed = false
    /// Blanks since the displays were last seen off.
    private var blanks = 0

    init(mac: Mac, options: Options, muteStateFile: URL) {
        self.mac = mac
        self.options = options
        self.muteStateFile = muteStateFile
    }

    /// Runs when the lid moves and every two seconds, which also retries audio
    /// changes that failed and notices a display that came back on.
    func check() {
        var closed = mac.lidIsClosed()
        updateSound(closed: closed)
        if closed == true, options.blankWhenClosed {
            if !wasClosed { blanks = 0 }
            if !wasClosed || (options.keepDisplaysOff && shouldBlankAgain()) {
                // Muting can be slow on a busy Mac, so the lid may have opened
                // since. Reading it again also lets a quick re-close blank again.
                closed = mac.lidIsClosed()
                if closed == true {
                    mac.blankDisplay()
                    blanks += 1
                }
            }
        }
        if wasClosed, closed == false { lidOpened() }
        wasClosed = closed == true
    }

    private func updateSound(closed: Bool?) {
        if isDark || (options.muteWhenClosed && closed == true) {
            mute()
        } else if options.muteWhenClosed ? closed == false : options.muteWhenDark {
            restoreAudio()
        }
    }

    /// Calls, a charger being plugged in and apps can turn a display on without
    /// any input. Give up on one that stays on, instead of trying forever.
    private func shouldBlankAgain() -> Bool {
        if mac.displayIsOn() != true { blanks = 0 }
        else if blanks < 3 { return true }
        return inputWasRecent()
    }

    private func inputWasRecent() -> Bool {
        guard let seconds = mac.secondsSinceInput() else { return false }
        return seconds < 3
    }

    private func mute() {
        // Save the original state only once, and before changing it. A retry or
        // restart must not replace it with the mute applied here.
        if savedMute() == nil {
            guard let muted = mac.isMuted(), save(muted) else { return }
        }
        if mac.isMuted() != true { _ = mac.setMuted(true) }
    }

    private func restoreAudio() {
        guard let original = savedMute() else { return }
        // Keep the file on failure, so the next check tries again.
        if mac.isMuted() == original || mac.setMuted(original) {
            try? FileManager.default.removeItem(at: muteStateFile)
        }
    }

    // install.sh and uninstall.sh read this file too: one line, true or false.
    private func savedMute() -> Bool? {
        guard let text = try? String(contentsOf: muteStateFile, encoding: .utf8) else { return nil }
        return Bool(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func save(_ muted: Bool) -> Bool {
        do {
            try FileManager.default.createDirectory(
                at: muteStateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("\(muted)\n".utf8).write(to: muteStateFile, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - This Mac

extension Mac {
    static func current(powerManager: io_service_t) -> Mac {
        let input = IOServiceGetMatchingService(0, IOServiceMatching("IOHIDSystem"))
        return Mac(
            lidIsClosed: { property("AppleClamshellState", of: powerManager) as? Bool },
            secondsSinceInput: {
                (property("HIDIdleTime", of: input) as? NSNumber).map { $0.doubleValue / 1_000_000_000 }
            },
            displayIsOn: {
                var displays = [CGDirectDisplayID](repeating: 0, count: 16)
                var count: UInt32 = 0
                guard CGGetOnlineDisplayList(16, &displays, &count) == .success, count > 0 else { return nil }
                return displays.prefix(Int(count)).contains { CGDisplayIsAsleep($0) == 0 }
            },
            blankDisplay: {
                let pmset = Process()
                pmset.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
                pmset.arguments = ["displaysleepnow"]
                do {
                    try pmset.run()
                    pmset.waitUntilExit()
                } catch {
                    FileHandle.standardError.write(Data("pmset did not run: \(error)\n".utf8))
                }
            },
            isMuted: { MuteControl.currentOutput()?.isMuted },
            setMuted: { MuteControl.currentOutput()?.set($0) ?? false }
        )
    }

    private static func property(_ name: String, of service: io_service_t) -> Any? {
        IORegistryEntryCreateCFProperty(service, name as CFString, nil, 0)?.takeRetainedValue()
    }
}

/// The mute switch of the current output device: the one volume keys use.
struct MuteControl {
    private let device: AudioObjectID
    /// 0 is the whole device. Some have only a switch per channel, from 1 up.
    private let elements: [AudioObjectPropertyElement]

    static func currentOutput() -> MuteControl? {
        let output = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        guard let device = read(output, of: AudioObjectID(kAudioObjectSystemObject)) else { return nil }
        let available = ([0, 1, 2] as [AudioObjectPropertyElement]).filter { element in
            var address = mute(element)
            var settable: DarwinBoolean = false
            return AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
        }
        guard let first = available.first else { return nil }
        return MuteControl(device: device, elements: first == 0 ? [0] : available)
    }

    var isMuted: Bool? {
        let values = elements.compactMap { Self.read(Self.mute($0), of: device) }
        return values.count == elements.count ? values.allSatisfy { $0 != 0 } : nil
    }

    func set(_ muted: Bool) -> Bool {
        elements.map { element in
            var address = Self.mute(element)
            var value: UInt32 = muted ? 1 : 0
            let size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectSetPropertyData(device, &address, 0, nil, size, &value) == noErr
        }.allSatisfy { $0 }
    }

    private static func mute(_ element: AudioObjectPropertyElement) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: element)
    }

    private static func read(_ address: AudioObjectPropertyAddress, of object: AudioObjectID) -> UInt32? {
        var address = address
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }
}

#if !TESTING
@main
enum Lidwatch {
    private static let queue = DispatchQueue(label: "lidwatch")
    private static var watcher: Watcher?

    static func main() {
        var options = Watcher.Options()
        var ignoresInput = false
        var showsMenuBar = false
        for argument in CommandLine.arguments.dropFirst() {
            switch argument {
            case "--mode=transition": options.keepDisplaysOff = false
            case "--mode=continuous": options.keepDisplaysOff = true
            case "--mute-when-closed=true": options.muteWhenClosed = true
            case "--mute-when-closed=false": options.muteWhenClosed = false
            case "--lid=true": options.blankWhenClosed = true
            case "--lid=false": options.blankWhenClosed = false
            case "--power-button=true": options.muteWhenDark = true
            case "--power-button=false": options.muteWhenDark = false
            case "--ignore-input=true": ignoresInput = true
            case "--ignore-input=false": ignoresInput = false
            case "--menu-bar=true": showsMenuBar = true
            case "--menu-bar=false": showsMenuBar = false
            default:
                let usage = """
                    Usage: lidwatch [--mode=transition|--mode=continuous] [--mute-when-closed=true|false]
                                    [--lid=true|false] [--power-button=true|false]
                                    [--ignore-input=true|false] [--menu-bar=true|false]

                    """
                FileHandle.standardError.write(Data(usage.utf8))
                exit(64)
            }
        }

        let powerManager = IOServiceGetMatchingService(0, IOServiceMatching("IOPMrootDomain"))
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/macbook-24x7-agents")
        let watcher = Watcher(
            mac: .current(powerManager: powerManager), options: options,
            muteStateFile: folder.appendingPathComponent("audio-mute-state"))
        self.watcher = watcher

        var controller: BlackoutController?
        if options.muteWhenDark {
            let blackout = BlackoutController(folder: folder, ignoresInput: ignoresInput, soundQueue: queue) { muted in
                watcher.isDark = muted
                watcher.check()
            }
            watcher.lidOpened = { DispatchQueue.main.async { blackout.lidOpened() } }
            // The first use of sound can take seconds on a busy Mac. Do that now.
            queue.async { _ = MuteControl.currentOutput() }
            controller = blackout
        }

        // macOS reports lid changes here as they happen.
        let port = IONotificationPortCreate(0)
        IONotificationPortSetDispatchQueue(port, queue)
        var notification: io_object_t = 0
        IOServiceAddInterestNotification(
            port, powerManager, kIOGeneralInterest, { _, _, _, _ in Lidwatch.watcher?.check() }, nil, &notification)

        // The timer covers everything else, and the lid if a report is missed.
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(200))
        timer.setEventHandler { watcher.check() }
        timer.activate()

        withExtendedLifetime(timer) {
            // The lid alone doesn't need AppKit, which takes more memory.
            guard controller != nil || showsMenuBar else { dispatchMain() }
            let app = NSApplication.shared
            app.setActivationPolicy(showsMenuBar ? .accessory : .prohibited)
            controller?.run()
            let menuBar = showsMenuBar ? MenuBar(
                    settings: Settings(watcher: CommandLine.arguments), blackout: controller) : nil
            withExtendedLifetime(menuBar) { app.run() }
        }
    }
}
#endif
