// Runs the watcher against a pretend Mac, one check at a time.

import AppKit

enum Outcome {
    case ok
    case fail
    /// The output changed, but macOS still reported an error.
    case changedButFailed
}

/// What happens during one check of the lid.
struct Step {
    var lid: Bool?
    /// The lid when it is read again before blanking. Defaults to `lid`.
    var lidAgain: Bool??
    /// Something else, like a volume key, changes the mute state first.
    var externalMute: Bool?
    var hasMuteControl = true
    var muting = Outcome.ok
    var unmuting = Outcome.ok
    var canSave = true
    /// A call or an app turns the display on first, without any input.
    var displayWakes = false
    /// Everything is black, with the power button.
    var dark = false
}

let closed = Step(lid: true)
let open = Step(lid: false)

func step(_ base: Step, _ change: (inout Step) -> Void) -> Step {
    var step = base
    change(&step)
    return step
}

final class Scenario {
    let name: String
    let folder: URL
    var muted: Bool
    var idle: Double = 10
    var blanks = 0
    /// nil when macOS doesn't say.
    var displayIsOn: Bool? = true
    var displayStaysOn = false
    /// How often the watcher reported that the lid opened.
    var opened = 0
    /// Mute changes, as "check action". Cleared for each session.
    var changes: [String] = []
    /// After each check: "muted saved", where saved is the file or "-".
    var states: [String] = []

    var file: URL { folder.appendingPathComponent("state/audio-mute-state") }

    init(_ name: String, muted: Bool) {
        self.name = name
        self.muted = muted
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("lidwatch-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        scenarios += 1
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    /// A new watcher each time, like a restart.
    func run(
        lid: Bool = true, keepDisplaysOff: Bool = false, mute: Bool = true, button: Bool = false, _ steps: [Step]
    ) {
        blanks = 0
        changes = []
        states = []
        var number = 0
        var step = steps[0]
        var lidReads = 0
        let mac = Mac(
            lidIsClosed: {
                lidReads += 1
                if lidReads > 1, let again = step.lidAgain { return again }
                return step.lid
            },
            secondsSinceInput: { self.idle },
            displayIsOn: { self.displayIsOn },
            blankDisplay: {
                self.blanks += 1
                if self.displayIsOn != nil { self.displayIsOn = self.displayStaysOn }
            },
            isMuted: { step.hasMuteControl ? self.muted : nil },
            setMuted: { target in
                self.changes.append("\(number) \(target ? "mute" : "unmute")")
                let outcome = target ? step.muting : step.unmuting
                if outcome != .fail { self.muted = target }
                return outcome == .ok
            })
        let watcher = Watcher(
            mac: mac,
            options: Watcher.Options(
                blankWhenClosed: lid, keepDisplaysOff: keepDisplaysOff, muteWhenClosed: mute, muteWhenDark: button),
            muteStateFile: file)
        opened = 0
        watcher.lidOpened = { self.opened += 1 }
        for next in steps {
            number += 1
            step = next
            lidReads = 0
            if let external = step.externalMute { muted = external }
            if step.displayWakes { displayIsOn = true }
            watcher.isDark = step.dark
            let folder = file.deletingLastPathComponent().path
            try! FileManager.default.setAttributes(
                [.posixPermissions: step.canSave ? 0o700 : 0o500], ofItemAtPath: folder)
            watcher.check()
            try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
            let saved = (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .newlines)
            states.append("\(muted) \(saved ?? "-")")
        }
    }

    func expect<T: Equatable>(_ what: String, _ actual: T, _ expected: T) {
        guard actual != expected else { return }
        print("\(name): unexpected \(what)\n  expected: \(expected)\n  actual:   \(actual)")
        failures += 1
    }
}

nonisolated(unsafe) var scenarios = 0
nonisolated(unsafe) var failures = 0

@main
enum Tests {
    static func main() {
        display()
        audio()
        restarts()
        darkAndLid()
        blackout()
        lights()
        input()
        guard failures == 0 else { exit(1) }
        print("watcher tests: OK (\(scenarios) scenarios)")
    }

    static func display() {
        for keepOff in [false, true] {
            let idle = Scenario("idle, keep off \(keepOff)", muted: false)
            idle.run(keepDisplaysOff: keepOff, mute: false, [closed, closed, closed])
            idle.expect("blanks", idle.blanks, 1)
            idle.expect("changes", idle.changes, [])
        }

        let active = Scenario("input while closed", muted: false)
        active.idle = 0
        active.run(keepDisplaysOff: true, mute: false, [closed, closed, closed])
        active.expect("blanks", active.blanks, 3)
        active.run(keepDisplaysOff: false, mute: false, [closed, closed, closed])
        active.expect("blanks without keep off", active.blanks, 1)

        let wakes = step(closed) { $0.displayWakes = true }
        for keepOff in [false, true] {
            let call = Scenario("woken without input, keep off \(keepOff)", muted: false)
            call.run(keepDisplaysOff: keepOff, mute: false, [closed, closed, wakes, closed, wakes, closed])
            call.expect("blanks", call.blanks, keepOff ? 3 : 1)
        }

        // Don't keep running pmset for a display that never turns off.
        let stuck = Scenario("display that stays on", muted: false)
        stuck.displayStaysOn = true
        stuck.run(keepDisplaysOff: true, mute: false, Array(repeating: closed, count: 9))
        stuck.expect("blanks", stuck.blanks, 3)
        stuck.run(keepDisplaysOff: true, mute: false, Array(repeating: closed, count: 9) + [open, closed, closed])
        stuck.expect("blanks after closing again", stuck.blanks, 5)
        stuck.idle = 0
        stuck.run(keepDisplaysOff: true, mute: false, Array(repeating: closed, count: 9))
        stuck.expect("blanks with input", stuck.blanks, 9)

        let unknown = Scenario("unknown display state", muted: false)
        unknown.displayIsOn = nil
        unknown.run(keepDisplaysOff: true, mute: false, [closed, closed, closed])
        unknown.expect("blanks", unknown.blanks, 1)

        // The lid can open while muting. Never blank an open Mac.
        let opened = Scenario("opened before blanking", muted: false)
        opened.idle = 0
        opened.run(keepDisplaysOff: true, [closed, step(closed) { $0.lidAgain = false }, open])
        opened.expect("blanks", opened.blanks, 1)
        opened.expect("states", opened.states, ["true false", "true false", "false -"])

        // Closing again before the next check must still count as a new close.
        let reclosed = Scenario("closed again after a skipped blank", muted: false)
        reclosed.run([step(closed) { $0.lidAgain = false }, closed, closed])
        reclosed.expect("blanks", reclosed.blanks, 1)
    }

    static func audio() {
        let unmutes = step(closed) { $0.externalMute = false }

        // Both display modes must keep audio muted, even without input.
        for keepOff in [false, true] {
            let external = Scenario("unmuted while closed, keep off \(keepOff)", muted: false)
            external.run(keepDisplaysOff: keepOff, [closed, unmutes, unmutes, closed, open, open])
            external.expect("blanks", external.blanks, 1)
            external.expect("changes", external.changes, ["1 mute", "2 mute", "3 mute", "5 unmute"])
            external.expect(
                "states", external.states,
                ["true false", "true false", "true false", "true false", "false -", "false -"])
        }

        let noControl = Scenario("output without a mute control", muted: false)
        noControl.run([step(closed) { $0.hasMuteControl = false }, closed, open])
        noControl.expect("changes", noControl.changes, ["2 mute", "3 unmute"])
        noControl.expect("states", noControl.states, ["false -", "true false", "false -"])

        for outcome in [Outcome.fail, .changedButFailed] {
            let failed = Scenario("first mute: \(outcome)", muted: false)
            failed.run([step(closed) { $0.muting = outcome }, closed, open])
            failed.expect("states", failed.states, ["\(outcome != .fail) false", "true false", "false -"])
        }

        // Nothing may be muted unless the original state is safely on disk.
        let unsaved = Scenario("state cannot be saved", muted: false)
        unsaved.run([step(closed) { $0.canSave = false }, closed, open])
        unsaved.expect("changes", unsaved.changes, ["2 mute", "3 unmute"])
        unsaved.expect("states", unsaved.states, ["false -", "true false", "false -"])
        let left = try! FileManager.default.contentsOfDirectory(atPath: unsaved.file.deletingLastPathComponent().path)
        unsaved.expect("files left behind", left, [])

        let alreadyMuted = Scenario("already muted", muted: true)
        alreadyMuted.run([closed, unmutes, open])
        alreadyMuted.expect("changes", alreadyMuted.changes, ["2 mute"])
        alreadyMuted.expect("states", alreadyMuted.states, ["true true", "true true", "true -"])

        let retries = Scenario("unmuting fails at first", muted: false)
        retries.run([
            closed, step(open) { $0.unmuting = .fail }, step(open) { $0.unmuting = .changedButFailed }, open, open,
        ])
        retries.expect("changes", retries.changes, ["1 mute", "2 unmute", "3 unmute"])
        retries.expect("states", retries.states, ["true false", "true false", "false false", "false -", "false -"])

        let mutedRetries = Scenario("restoring mute fails at first", muted: true)
        mutedRetries.run([closed, step(open) { $0.externalMute = false; $0.muting = .fail }, open])
        mutedRetries.expect("states", mutedRetries.states, ["true true", "false true", "true -"])

        let rapid = Scenario("closed again before audio was restored", muted: false)
        rapid.run([closed, step(open) { $0.unmuting = .changedButFailed }, closed, open])
        rapid.expect("blanks", rapid.blanks, 2)
        rapid.expect("states", rapid.states, ["true false", "false false", "true false", "false -"])

        let second = Scenario("second close saves the new state", muted: false)
        second.run([closed, open, step(closed) { $0.externalMute = true }, open])
        second.expect("states", second.states, ["true false", "false -", "true true", "true -"])

        let unknown = Scenario("unknown lid changes nothing", muted: false)
        unknown.run([closed, Step(lid: nil), unmutes, open])
        unknown.expect("changes", unknown.changes, ["1 mute", "3 mute", "4 unmute"])
        unknown.expect("states", unknown.states, ["true false", "true false", "true false", "false -"])
    }

    static func restarts() {
        // A new watcher must keep the state saved by the one before it.
        for original in [false, true] {
            let restart = Scenario("restart, originally muted \(original)", muted: original)
            restart.run([closed])
            restart.expect("states", restart.states, ["true \(original)"])
            restart.run([step(closed) { $0.externalMute = false }, closed])
            restart.expect("states after a restart", restart.states, ["true \(original)", "true \(original)"])
            restart.run([open, open])
            restart.expect("states after opening", restart.states, ["\(original) -", "\(original) -"])
        }

        let off = Scenario("muting turned off leaves a saved state alone", muted: true)
        try! Data("false\n".utf8).write(to: off.file)
        off.run(keepDisplaysOff: true, mute: false, [open, step(closed) { $0.externalMute = false }, closed, open])
        off.expect("changes", off.changes, [])
        off.expect("states", off.states, ["true false", "false false", "false false", "false false"])
    }

    static func darkAndLid() {
        let dark = step(open) { $0.dark = true }
        let darkClosed = step(closed) { $0.dark = true }

        // Whichever of the two ends last must bring the original sound back.
        for mute in [false, true] {
            let nested = Scenario("lid closed while dark, mute \(mute)", muted: false)
            nested.run(mute: mute, button: true, [open, dark, darkClosed, dark, open, open])
            nested.expect(
                "states", nested.states,
                ["false -", "true false", "true false", "true false", "false -", "false -"])
            nested.expect("lid openings", nested.opened, 1)

            let crossed = Scenario("light again while closed, mute \(mute)", muted: false)
            crossed.run(mute: mute, button: true, [dark, darkClosed, closed, open])
            crossed.expect(
                "states", crossed.states,
                ["true false", "true false", mute ? "true false" : "false -", "false -"])
        }

        let unmuted = Scenario("unmuted while dark", muted: false)
        unmuted.run(mute: false, button: true, [dark, step(dark) { $0.externalMute = false }, open])
        unmuted.expect("changes", unmuted.changes, ["1 mute", "2 mute", "3 unmute"])

        // With only the power button, closing the lid is left to macOS.
        let buttonOnly = Scenario("power button without the lid", muted: false)
        buttonOnly.run(lid: false, mute: false, button: true, [closed, closed, open, dark, Step(lid: nil)])
        buttonOnly.expect("blanks", buttonOnly.blanks, 0)
        buttonOnly.expect("lid openings", buttonOnly.opened, 1)
        buttonOnly.expect("states", buttonOnly.states, ["false -", "false -", "false -", "true false", "false -"])
    }

    static func blackout() {
        var log: [String] = []
        let blackout = Blackout(
            controls: Blackout.Controls(
                blockInput: { log.append("block") },
                allowInput: { log.append("allow") },
                paintBlack: { log.append("black") },
                unpaint: { log.append("picture") },
                lightsOff: { log.append($0 ? "all lights off" : "lights off") },
                lightsBack: { log.append("lights on") },
                setMuted: { log.append($0 ? "mute" : "unmute") },
                keepAwake: { log.append($0 ? "awake" : "may sleep") }))
        let start = ["block", "black", "awake", "mute", "all lights off"]
        let end = ["allow", "picture", "lights on", "unmute", "may sleep"]
        let test = Scenario("blackout", muted: false)
        func expect(_ what: String, _ expected: [String], dark: Bool, _ action: () -> Void) {
            log = []
            action()
            test.expect(what, log, expected)
            test.expect("\(what): dark", blackout.isDark, dark)
        }

        expect("end when not dark", [], dark: false) { blackout.end() }
        expect("refresh when not dark", [], dark: false) { blackout.refresh() }
        expect("start", start, dark: true) { blackout.start() }
        expect("start again", [], dark: true) { blackout.start() }
        expect("refresh", ["block", "black", "lights off"], dark: true) { blackout.refresh() }
        expect("new display", ["block", "black", "all lights off"], dark: true) {
            blackout.refresh(displaysChanged: true)
        }
        expect("end", end, dark: false) { blackout.end() }
        expect("start after end", start, dark: true) { blackout.start() }
    }

    static func lights() {
        let test = Scenario("lights", muted: false)
        let file = test.folder.appendingPathComponent("lights/levels")
        var levels = ["screen": 0.8, "keyboard": 0, "monitor a": 70]
        var connected: Set = ["screen", "keyboard", "monitor a"]
        func make() -> Lights {
            Lights(
                read: { all in levels.filter { connected.contains($0.key) && (all || !$0.key.hasPrefix("monitor")) } },
                set: { new in
                    let reached = connected.intersection(new.keys)
                    for name in reached { levels[name] = new[name] }
                    return reached
                }, file: file)
        }
        func expect(_ what: String, _ expected: Lights.Levels, saved: Bool) {
            test.expect(what, levels, expected)
            test.expect("\(what): saved", FileManager.default.fileExists(atPath: file.path), saved)
        }
        let original = levels

        make().off()
        expect("off", ["screen": 0, "keyboard": 0, "monitor a": 0], saved: true)
        // Automatic brightness turns the screen up again.
        levels["screen"] = 0.2
        make().off(monitorsToo: false)
        expect("off again", ["screen": 0, "keyboard": 0, "monitor a": 0], saved: true)
        // A new instance each time, like after a crash.
        make().back()
        expect("back", original, saved: false)
        make().back()
        expect("back again", original, saved: false)

        make().off()
        connected.remove("monitor a")
        make().back()
        expect("monitor unplugged while dark", ["screen": 0.8, "keyboard": 0, "monitor a": 0], saved: true)
        make().off()
        connected.insert("monitor a")
        make().back()
        expect("monitor back", original, saved: false)

        // Nothing may be turned off unless its level is safely on disk.
        try! FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: file.deletingLastPathComponent().path)
        make().off()
        expect("levels cannot be saved", original, saved: false)
        try! FileManager.default.setAttributes(
            [.posixPermissions: 0o700], ofItemAtPath: file.deletingLastPathComponent().path)
    }

    static func input() {
        let test = Scenario("input", muted: false)
        var presses = 0
        let blocker = InputBlocker { presses += 1 }
        func key(_ code: Int64, down: Bool = true, _ flags: CGEventFlags = [], from sender: Int64 = 0) -> CGEvent {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down)!
            event.flags = flags
            event.setIntegerValueField(.eventSourceUnixProcessID, value: sender)
            return event
        }
        func passes(_ event: CGEvent, as type: CGEventType? = nil) -> Bool { blocker.passes(type ?? event.type, event) }
        let shortcut: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]

        test.expect("typing passes", passes(key(0)), false)
        test.expect("letting go passes", passes(key(0, down: false)), true)
        test.expect("typing by an agent passes", passes(key(0, from: 4242)), true)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .scrollWheel, .leftMouseDragged] {
            test.expect("mouse \(type.rawValue) passes", passes(key(0), as: type), false)
            test.expect("mouse \(type.rawValue) by an agent passes", passes(key(0, from: 4242), as: type), true)
        }
        test.expect("mouse up passes", passes(key(0), as: .leftMouseUp), true)
        test.expect("presses while typing", presses, 0)

        // Keys held when it went dark must be let go, but not pressed again.
        test.expect("Command down passes", passes(key(55, .maskCommand), as: .flagsChanged), false)
        test.expect("Command and Shift down passes", passes(key(56, [.maskCommand, .maskShift]), as: .flagsChanged), false)
        test.expect("Shift up passes", passes(key(56, .maskCommand), as: .flagsChanged), true)
        test.expect("Command up passes", passes(key(55), as: .flagsChanged), true)

        func system(_ subtype: Int16) -> CGEvent {
            let event = NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: subtype, data1: 0, data2: 0)!.cgEvent!
            event.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
            return event
        }
        test.expect("power button passes", passes(system(16)), false)
        test.expect("power button presses", presses, 1)
        test.expect("volume keys pass", passes(system(8)), false)
        test.expect("volume key presses", presses, 1)
        test.expect("shortcut passes", passes(key(InputBlocker.shortcutKey, shortcut)), false)
        test.expect("shortcut presses", presses, 2)
        _ = passes(key(InputBlocker.shortcutKey))
        _ = passes(key(InputBlocker.shortcutKey, [.maskCommand]))
        let repeated = key(InputBlocker.shortcutKey, shortcut)
        repeated.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        _ = passes(repeated)
        test.expect("other keys and repeats", presses, 2)
    }
}
