// Runs the watcher against a pretend Mac, one check at a time.

import Foundation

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
    func run(keepDisplaysOff: Bool = false, mute: Bool = true, _ steps: [Step]) {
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
            mac: mac, keepDisplaysOff: keepDisplaysOff, muteWhenClosed: mute, muteStateFile: file)
        for next in steps {
            number += 1
            step = next
            lidReads = 0
            if let external = step.externalMute { muted = external }
            if step.displayWakes { displayIsOn = true }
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
}
