// Mac24x7.app: a window for the options of the mac24x7 command inside it.
// The watcher keeps running after this window is closed.

import SwiftUI

@main
struct Mac24x7App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Mac24x7", id: "main") {
            ContentView(model: delegate.model)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) {
                Link("Mac24x7 Website", destination: Links.website)
                Link("Report a Problem", destination: Links.issues)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Model()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The watcher starts from this app's folder at every login, so it can't
        // stay in Downloads or on the disk image.
        let path = Bundle.main.bundlePath
        if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") {
            let alert = NSAlert()
            alert.messageText = "Move Mac24x7 to Applications first"
            alert.informativeText = "Drag it into your Applications folder, then open it from there."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        model.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

enum Links {
    static let website = URL(string: "https://mac24x7.apoorvdarshan.com/")!
    static let source = URL(string: "https://github.com/apoorvdarshan/macbook-24x7-agents")!
    static let issues = URL(string: "https://github.com/apoorvdarshan/macbook-24x7-agents/issues")!
    static let sponsor = URL(string: "https://github.com/sponsors/apoorvdarshan")!
    static let latest = URL(string: "https://api.github.com/repos/apoorvdarshan/macbook-24x7-agents/releases/latest")!
    static let permission = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
}

// MARK: - Options

/// The options of `mac24x7 on`. With neither the lid nor the button, it is off.
struct Settings: Equatable {
    var lid = false
    var keepDisplaysOff = false
    var mute = false
    var button = false
    var ignoreInput = false
    var menuBar = true

    var isOn: Bool { lid || button }

    /// The mac24x7 command that applies these settings.
    var command: [String] {
        guard isOn else { return ["off"] }
        var command = ["on"]
        if lid, keepDisplaysOff { command.append("--keep-displays-off") }
        if lid, mute { command.append("--mute-when-closed") }
        if button { command.append(lid ? "--power-button" : "--only-power-button") }
        if button, ignoreInput { command.append("--ignore-input") }
        if menuBar { command.append("--menu-bar") }
        return command
    }

    /// Reads them back from the installed watcher's arguments.
    init(watcher arguments: [String]) {
        lid = !arguments.contains("--lid=false")
        keepDisplaysOff = arguments.contains("--mode=continuous")
        mute = arguments.contains("--mute-when-closed=true")
        button = arguments.contains("--power-button=true")
        ignoreInput = arguments.contains("--ignore-input=true")
        menuBar = arguments.contains("--menu-bar=true")
    }

    init() {}
}

// MARK: - Model

@MainActor
final class Model: ObservableObject {
    @Published private(set) var settings = Settings()
    @Published private(set) var isBusy = false
    /// From the watcher's state file: whether macOS has yet to allow ignoring input.
    @Published private(set) var needsPermission = false
    @Published private(set) var newVersion: String?
    @Published var problem: String?

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    private let resources = Bundle.main.resourceURL!
    private let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
    private var timer: Timer?

    func start() {
        refresh()
        // After an update, or when set up with Homebrew or from a clone, switch
        // to the watcher in this app and keep the options.
        if let arguments = installed(), settings.isOn, !isCurrent(arguments) { apply(settings) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        Task { await checkForUpdate() }
    }

    func set<Value>(_ option: WritableKeyPath<Settings, Value>, to value: Value) {
        var new = settings
        new[keyPath: option] = value
        if new != settings { apply(new) }
    }

    func goDark() {
        Task {
            isBusy = true
            let result = await run(["dark"])
            isBusy = false
            if result.status != 0 { problem = result.output }
        }
    }

    // MARK: State

    private func refresh() {
        guard !isBusy else { return }
        if let arguments = installed() {
            let current = Settings(watcher: arguments)
            if current != settings { settings = current }
        } else if settings.isOn {
            settings.lid = false
            settings.button = false
        }
        let state = (try? String(
            contentsOf: library.appendingPathComponent("Application Support/macbook-24x7-agents/button-state"),
            encoding: .utf8)) ?? ""
        let needed = state.contains("needs-permission")
        if needed != needsPermission { needsPermission = needed }
    }

    private var plist: [String: Any]? {
        let file = library.appendingPathComponent("LaunchAgents/com.\(NSUserName()).lidwatch.plist")
        return NSDictionary(contentsOf: file) as? [String: Any]
    }

    private func installed() -> [String]? {
        plist?["ProgramArguments"] as? [String]
    }

    private func isCurrent(_ arguments: [String]) -> Bool {
        let environment = plist?["EnvironmentVariables"] as? [String: String]
        return environment?["MAC24X7_VERSION"] == version
            && arguments.first?.hasPrefix(Bundle.main.bundleURL.resolvingSymlinksInPath().path + "/") == true
    }

    // MARK: Changes

    private func apply(_ new: Settings) {
        guard !isBusy else { return }
        let old = settings
        settings = new
        isBusy = true
        Task {
            defer { isBusy = false }
            guard await allowSleepChange(new.lid) else {
                settings = old
                return
            }
            let result = await run(new.command)
            if result.status != 0 {
                settings = old
                problem = result.output
            }
        }
    }

    /// Changing how the Mac sleeps needs an administrator. The command would ask
    /// in Terminal, so do that part first, with the macOS password window.
    private func allowSleepChange(_ awake: Bool) async -> Bool {
        let script = resources.appendingPathComponent("sleep-settings.sh").path
        let mode = awake ? "awake" : "normal"
        if await run([script, mode, "--check"], as: "/bin/sh").status == 0 { return true }
        let quoted = "'" + script.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let source = "do shell script \"/bin/sh \" & \(Self.literal(quoted)) & \" \(mode)\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        guard let error = error else { return true }
        let cancelled = error[NSAppleScript.errorNumber] as? Int == -128
        if !cancelled { problem = error[NSAppleScript.errorMessage] as? String ?? "macOS refused the change." }
        return false
    }

    private static func literal(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Runs the mac24x7 command in this app.
    private func run(_ arguments: [String], as program: String? = nil) async -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = program.map(URL.init(fileURLWithPath:)) ?? resources.appendingPathComponent("mac24x7")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        return await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                do {
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: (process.terminationStatus, output))
                } catch {
                    continuation.resume(returning: (-1, error.localizedDescription))
                }
            }
        }
    }

    // MARK: Updates

    private func checkForUpdate() async {
        struct Release: Decodable { let tag_name: String }
        guard let (data, _) = try? await URLSession.shared.data(from: Links.latest),
            let release = try? JSONDecoder().decode(Release.self, from: data)
        else { return }
        let latest = release.tag_name.trimmingCharacters(in: ["v"])
        if latest.compare(version, options: .numeric) == .orderedDescending { newVersion = latest }
    }
}

// MARK: - Window

struct ContentView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                Section {
                    toggle("Keep running with the lid closed", \.lid, "The screen turns off. Your agents don't.")
                    if model.settings.lid {
                        toggle("Turn displays off again", \.keepDisplaysOff, "If a call, the charger or an app wakes one.")
                        toggle("Mute while closed", \.mute, "Your sound comes back when you open the lid.")
                    }
                }
                Section {
                    toggle(
                        "Black out with the power button", \.button,
                        "One tap turns the screens and keyboard light off and mutes the sound. Tap again to come back.")
                    if model.settings.button {
                        toggle("Ignore typing and clicks", \.ignoreInput, "While it is black. Agents can still type and click.")
                        if model.settings.ignoreInput, model.needsPermission { permission }
                        test
                    }
                }
                Section {
                    toggle("Show in the menu bar", \.menuBar).disabled(!model.settings.isOn)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .disabled(model.isBusy)
            footer
        }
        .frame(width: 460)
        .animation(.default, value: model.settings)
        .alert(
            "That didn't work", isPresented: Binding(get: { model.problem != nil }, set: { _ in model.problem = nil })
        ) {
        } message: {
            Text(model.problem ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Mac24x7").font(.title2.bold())
                Text(status).foregroundStyle(.secondary)
            }
            Spacer()
            if model.isBusy { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    private var status: String {
        switch (model.settings.lid, model.settings.button) {
        case (true, _): return "On. This Mac stays awake, even with the lid closed."
        case (false, true): return "On. Closing the lid still sleeps this Mac."
        default: return "Off. This Mac sleeps as usual."
        }
    }

    private var permission: some View {
        LabeledContent {
            Button("Open Settings") { NSWorkspace.shared.open(Links.permission) }
        } label: {
            Label("macOS has to allow this", systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
            if #available(macOS 27.3, *) {
                Text("Click +, choose Mac24x7Helper and allow it to control the entire Mac.")
            } else {
                Text("Turn on Mac24x7Helper in the list.")
            }
        }
    }

    private var test: some View {
        LabeledContent {
            Button("Go Dark") { model.goDark() }
        } label: {
            Text("Try it")
            Text("The power button, ⌃⌥⌘B, or closing and opening the lid brings everything back.")
        }
    }

    private func toggle(
        _ title: LocalizedStringKey, _ option: WritableKeyPath<Settings, Bool>, _ detail: LocalizedStringKey? = nil
    ) -> some View {
        Toggle(isOn: Binding(get: { model.settings[keyPath: option] }, set: { model.set(option, to: $0) })) {
            Text(title)
            if let detail { Text(detail) }
        }
        .toggleStyle(.switch)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if let version = model.newVersion {
                Link("Get version \(version)", destination: Links.website).bold()
            } else {
                Text("Version \(model.version)").foregroundStyle(.secondary)
            }
            Spacer()
            Link("Website", destination: Links.website)
            Link("Source Code", destination: Links.source)
            Link("Support", destination: Links.sponsor)
        }
        .font(.callout)
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
    }
}
