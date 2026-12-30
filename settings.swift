// The options of `mac24x7 on`, and how the app and the menu bar icon change them.

import Foundation

/// The options of `mac24x7 on`.
struct Settings: Equatable {
    var isOn = false
    var keepDisplaysOff = false
    var mute = false
    var menuBar = false

    /// The mac24x7 command that applies these settings.
    var command: [String] {
        guard isOn else { return ["off"] }
        var command = ["on"]
        if keepDisplaysOff { command.append("--keep-displays-off") }
        if mute { command.append("--mute-when-closed") }
        if menuBar { command.append("--menu-bar") }
        return command
    }

    /// Reads them back from the installed watcher's arguments.
    init(watcher arguments: [String]) {
        // Version 1.2.0 could also be on without the lid.
        isOn = !arguments.contains("--lid=false")
        keepDisplaysOff = arguments.contains("--mode=continuous")
        mute = arguments.contains("--mute-when-closed=true")
        menuBar = arguments.contains("--menu-bar=true")
    }

    init() {}
}

/// The mac24x7 command inside Mac24x7.app.
struct Command {
    enum Outcome: Equatable { case done, cancelled, failed(String) }

    let resources: URL

    /// Calls back on the main thread. When the watcher itself does this, it is
    /// replaced by a new one before that. The command keeps running.
    func apply(_ settings: Settings, then finish: @escaping (Outcome) -> Void) {
        DispatchQueue.global().async {
            var outcome = allowSleepChange(settings.isOn)
            if outcome == .done {
                let result = run(resources.appendingPathComponent("mac24x7"), settings.command)
                if result.status != 0 { outcome = .failed(result.output) }
            }
            DispatchQueue.main.async { finish(outcome) }
        }
    }

    /// Changing how the Mac sleeps needs an administrator. The command would ask
    /// in Terminal, so do that part first, with the macOS password window.
    private func allowSleepChange(_ awake: Bool) -> Outcome {
        let script = resources.appendingPathComponent("sleep-settings.sh")
        let mode = awake ? "awake" : "normal"
        if run(script, [mode, "--check"]).status == 0 { return .done }
        // Quoted for the shell, then for AppleScript.
        let path = "'" + script.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let text = "/bin/sh \(path) \(mode)"
            .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        DispatchQueue.main.sync {
            _ = NSAppleScript(source: "do shell script \"\(text)\" with administrator privileges")?
                .executeAndReturnError(&error)
        }
        guard let error = error else { return .done }
        if error[NSAppleScript.errorNumber] as? Int == -128 { return .cancelled }
        return .failed(error[NSAppleScript.errorMessage] as? String ?? "macOS refused the change.")
    }

    /// Waits until it is done, so don't use it on the main thread.
    private func run(_ program: URL, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus, output)
    }
}
