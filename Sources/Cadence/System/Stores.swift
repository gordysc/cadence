import AppKit
import CadenceCore
import Foundation
import Observation
import UserNotifications

/// The app's settings, saved in UserDefaults.
///
/// Each property writes through to UserDefaults in its `didSet`, so the
/// settings survive relaunches. `@Observable` lets views react to changes.
@MainActor
@Observable
final class Preferences {
    /// The keys in UserDefaults.
    private enum Key {
        /// Show the menu bar item.
        static let showMenuBar = "showMenuBar"
        /// Notify when a job fails.
        static let notifyOnFailure = "notifyOnFailure"
        /// The script library's path.
        static let scriptsFolder = "scriptsFolder"
        /// Show macOS's own services in the sidebar.
        static let showAppleServices = "showAppleServices"
    }

    /// Whether the menu bar item is shown.
    var showMenuBar: Bool {
        didSet { UserDefaults.standard.set(showMenuBar, forKey: Key.showMenuBar) }
    }

    /// Whether to post a notification when a job fails.
    var notifyOnFailure: Bool {
        didSet { UserDefaults.standard.set(notifyOnFailure, forKey: Key.notifyOnFailure) }
    }

    /// Whether the sidebar lists macOS's own services.
    var showAppleServices: Bool {
        didSet { UserDefaults.standard.set(showAppleServices, forKey: Key.showAppleServices) }
    }

    /// The folder the script library reads.
    var scriptsFolder: URL {
        didSet { UserDefaults.standard.set(scriptsFolder.path, forKey: Key.scriptsFolder) }
    }

    /// The default library: `~/Library/Application Support/Cadence/Scripts`.
    static var defaultScriptsFolder: URL {
        URL.applicationSupportDirectory.appending(path: "Cadence/Scripts", directoryHint: .isDirectory)
    }

    /// Loads the settings. Missing keys get their defaults.
    init() {
        let defaults = UserDefaults.standard
        // `register(defaults:)` supplies values for keys that were never set,
        // without writing them.
        defaults.register(defaults: [Key.showMenuBar: true, Key.notifyOnFailure: true, Key.showAppleServices: false])
        showMenuBar = defaults.bool(forKey: Key.showMenuBar)
        notifyOnFailure = defaults.bool(forKey: Key.notifyOnFailure)
        showAppleServices = defaults.bool(forKey: Key.showAppleServices)
        // `.map` on an Optional runs only when the string exists.
        scriptsFolder = defaults.string(forKey: Key.scriptsFolder).map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? Self.defaultScriptsFolder
        try? FileManager.default.createDirectory(at: scriptsFolder, withIntermediateDirectories: true)
    }
}

/// Reads and writes your crontab with `/usr/bin/crontab`.
enum CrontabStore {
    /// The tool's path.
    static let path = "/usr/bin/crontab"

    /// Your crontab's text, or empty if you have none.
    ///
    /// - Returns: The text.
    static func read() async -> String {
        // `crontab -l` exits 1 with "no crontab for <user>" when there is none.
        guard let output = try? await Shell.run(path, ["-l"]), output.status == 0 else { return "" }
        return output.stdout
    }

    /// Replaces your crontab. An empty crontab is removed instead.
    ///
    /// macOS may ask you to allow Cadence to "administer your computer" the
    /// first time; that's the system guarding cron.
    ///
    /// - Parameter crontab: The new contents.
    /// - Throws: crontab's error.
    static func write(_ crontab: Crontab) async throws {
        if crontab.text.isEmpty {
            _ = try? await Shell.run(path, ["-r"])
        } else {
            try await Shell.check(path, ["-"], input: Data(crontab.text.utf8))
        }
    }
}

/// Saves script runs to `~/Library/Application Support/Cadence/runs.json`.
enum RunHistory {
    /// The most runs kept.
    static let limit = 100

    /// The file.
    static var url: URL {
        URL.applicationSupportDirectory.appending(path: "Cadence/runs.json")
    }

    /// Loads saved runs, newest first.
    ///
    /// - Returns: The runs, or none if the file is missing or unreadable.
    static func load() -> [ScriptRun] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([ScriptRun].self, from: data)) ?? []
    }

    /// Saves finished runs, keeping the newest ``limit``.
    ///
    /// - Parameter runs: Runs, newest first.
    static func save(_ runs: [ScriptRun]) {
        let finished = Array(runs.filter(\.isFinished).prefix(limit))
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(finished).write(to: url, options: .atomic)
    }
}

/// Posts user notifications, and opens the job when one is clicked.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// Called with a job ID when you click a notification.
    var onOpenJob: ((String) -> Void)?

    /// Becomes the notification center's delegate, so clicks reach ``onOpenJob``.
    override init() {
        super.init()
        // Outside an app bundle (e.g. `swift run`) the notification center
        // has no app to attach to and would crash, so skip it there.
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks for permission once. Later calls return the saved answer silently.
    func requestPermission() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    /// Posts a notification.
    ///
    /// - Parameters:
    ///   - title: The headline.
    ///   - body: The detail.
    ///   - jobID: The job to open when clicked.
    func post(title: String, body: String, jobID: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["jobID": jobID]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Shows notifications even while Cadence is the active app.
    ///
    /// `nonisolated` because the system calls this on its own queue, not the
    /// main actor; it touches no state, so that's safe.
    ///
    /// - Parameters:
    ///   - center: The notification center.
    ///   - notification: The notification about to show.
    /// - Returns: How to present it.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Opens the job when you click a notification.
    ///
    /// - Parameters:
    ///   - center: The notification center.
    ///   - response: Which notification you clicked.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard let jobID = response.notification.request.content.userInfo["jobID"] as? String else { return }
        // Hop back to the main actor to touch the callback and the UI.
        await MainActor.run {
            NSApp.activate()
            self.onOpenJob?(jobID)
        }
    }
}
