import AppKit
import CadenceCore
import SwiftUI

/// The app's entry point.
///
/// `@main` marks where the program starts. For a SwiftUI `App`, Swift
/// generates the `main()` that creates this struct and runs the app.
@main
struct CadenceApp: App {
    /// Connects a small AppKit delegate, for the lifecycle hooks SwiftUI lacks.
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// The model behind every view.
    ///
    /// `@State` makes SwiftUI create it once and keep it for the app's life.
    /// The `App` struct itself is rebuilt often; a plain `let` would make a
    /// new model each time.
    @State private var model = AppModel()

    /// The app's scenes: the main window, the menu bar item and Settings.
    var body: some Scene {
        // `Window` (not `WindowGroup`): one main window, which the menu bar
        // item can bring back with `openWindow(id: "main")`.
        Window("Cadence", id: "main") {
            ContentView(model: model)
                .onAppear { appDelegate.model = model }
        }
        .defaultSize(width: 1_120, height: 720)
        .commands {
            // Adds our items to the File menu, replacing "New Window".
            CommandGroup(replacing: .newItem) {
                Button("New Launch Agent…") { model.newJob() }
                    .keyboardShortcut("n")
                Button("New Cron Job…") { model.newCronJob() }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                Button("New Script…") { model.editor = .newScript }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(after: .toolbar) {
                Button("Refresh") { Task { await model.refreshAll() } }
                    .keyboardShortcut("r")
            }
        }

        // The menu bar item. `isInserted` ties its presence to the setting.
        // `preferences` is a `let` on the model, so build the binding by hand.
        MenuBarExtra(isInserted: Binding(
            get: { model.preferences.showMenuBar },
            set: { model.preferences.showMenuBar = $0 }
        )) {
            MenuBarView(model: model)
        } label: {
            // A badge-like symbol swap when something needs attention.
            Image(systemName: model.failingJobs.isEmpty ? "clock.badge.checkmark" : "clock.badge.exclamationmark")
        }
        .menuBarExtraStyle(.window)

        // `Settings` adds Cadence › Settings… (⌘,) and its window.
        Settings {
            SettingsView(model: model)
        }
    }
}

/// Handles app lifecycle events SwiftUI doesn't expose.
///
/// A `class` that inherits from `NSObject`, because AppKit's delegate
/// protocols come from Objective-C and require it.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The model, set once the main window appears.
    @MainActor var model: AppModel? {
        didSet {
            // Clicking a failure notification opens that job.
            model?.notifier.onOpenJob = { [weak model] id in
                model?.section = .agents
                model?.selection = .job(id)
            }
            if model?.preferences.notifyOnFailure == true {
                model?.notifier.requestPermission()
            }
        }
    }

    /// Keeps Cadence running after the window closes while the menu bar item is shown.
    ///
    /// - Parameter sender: The app.
    /// - Returns: `true` to quit when the last window closes.
    @MainActor
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(model?.preferences.showMenuBar ?? false)
    }
}
