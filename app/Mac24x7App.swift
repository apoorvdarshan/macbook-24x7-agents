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
}

// MARK: - Model

@MainActor
final class Model: ObservableObject {
    @Published private(set) var settings = Settings()
    @Published private(set) var isBusy = false
    @Published private(set) var newVersion: String?
    @Published var problem: String?

    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""

    private let command = Command(resources: Bundle.main.resourceURL!)
    private let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library")
    private var timer: Timer?

    func start() {
        refresh()
        // After an update, or when set up with Homebrew or from a clone, switch
        // to the watcher in this app and keep the options.
        if let arguments = installed(), !isCurrent(arguments) { apply(settings) }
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

    // MARK: State

    private func refresh() {
        guard !isBusy else { return }
        if let arguments = installed() {
            let current = Settings(watcher: arguments)
            if current != settings { settings = current }
        } else if settings.isOn {
            settings.isOn = false
        }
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

    private func apply(_ new: Settings) {
        guard !isBusy else { return }
        let old = settings
        settings = new
        isBusy = true
        command.apply(new) { outcome in
            self.isBusy = false
            if outcome != .done { self.settings = old }
            if case .failed(let reason) = outcome { self.problem = reason }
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
                    toggle("Keep running with the lid closed", \.isOn, "The screen turns off. Your agents don't.")
                    if model.settings.isOn {
                        toggle("Turn displays off again", \.keepDisplaysOff, "If a call, the charger or an app wakes one.")
                        toggle("Mute while closed", \.mute, "Your sound comes back when you open the lid.")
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
        model.settings.isOn
            ? "On. This Mac stays awake, even with the lid closed." : "Off. This Mac sleeps as usual."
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
