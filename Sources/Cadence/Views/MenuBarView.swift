import AppKit
import CadenceCore
import SwiftUI

/// The menu bar popover: health, what runs next, and quick actions.
struct MenuBarView: View {
    /// The app model.
    var model: AppModel
    /// Opens a window scene by ID.
    @Environment(\.openWindow) private var openWindow

    /// The popover.
    var body: some View {
        let failing = model.failingJobs
        let upcoming = Array(model.upcoming.prefix(5))
        VStack(alignment: .leading, spacing: 0) {
            // Health summary.
            HStack(spacing: 10) {
                Image(systemName: failing.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(failing.isEmpty ? .green : .orange)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Cadence").font(.headline)
                    Text(failing.isEmpty ? "All jobs healthy"
                         : failing.count == 1 ? "1 job needs attention" : "\(failing.count) jobs need attention")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)

            if !failing.isEmpty {
                MenuSectionTitle("Needs Attention")
                ForEach(failing.prefix(4)) { job in
                    HStack(spacing: 8) {
                        JobIcon(job: job, size: 20)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(job.displayName).lineLimit(1).truncationMode(.middle)
                            if case .failed(let status) = model.state(of: job) {
                                Text(LaunchctlOutput.describeExit(status)).font(.caption).foregroundStyle(.red)
                            }
                        }
                        Spacer()
                        Button("Run Again", systemImage: "arrow.clockwise") { Task { await model.runNow(job) } }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .help("Run again")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .onTapGesture { open(.attention, .job(job.id)) }
                }
            }

            MenuSectionTitle("Up Next")
            if upcoming.isEmpty {
                Text("Nothing scheduled this week.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
            } else {
                ForEach(upcoming) { run in
                    HStack(spacing: 8) {
                        Text(run.title).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(nextRunText(run.date))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        switch run.source {
                        case .launchd(let id): open(.upNext, .job(id))
                        case .cron(let id): open(.upNext, .cron(id))
                        }
                    }
                }
            }

            Divider().padding(.top, 10)
            HStack {
                Button("Open Cadence") { open(nil, nil) }
                Spacer()
                SettingsLink { Text("Settings…") }
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
            .padding(12)
        }
        .frame(width: 320)
    }

    /// Brings up the main window, optionally on a section and selection.
    ///
    /// - Parameters:
    ///   - section: The section to show, or `nil` to keep the current one.
    ///   - selection: What to select.
    private func open(_ section: SidebarSection?, _ selection: Selection?) {
        openWindow(id: "main")
        NSApp.activate()
        if let section { model.section = section }
        // The section change clears the selection on the next update, so set it after that.
        Task { if let selection { model.selection = selection } }
    }
}

/// A small grey heading inside the popover.
struct MenuSectionTitle: View {
    /// The heading.
    var title: String

    /// Makes a heading.
    ///
    /// - Parameter title: The text.
    init(_ title: String) {
        self.title = title
    }

    /// The heading.
    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }
}

/// The Settings window.
struct SettingsView: View {
    /// The app model.
    @Bindable var model: AppModel

    /// The settings form.
    var body: some View {
        // `@Bindable` on a nested object makes `$preferences.showMenuBar` work.
        @Bindable var preferences = model.preferences
        Form {
            Section("General") {
                Toggle("Show Cadence in the menu bar", isOn: $preferences.showMenuBar)
                Toggle("Notify me when a job fails", isOn: $preferences.notifyOnFailure)
                    .onChange(of: preferences.notifyOnFailure) {
                        if preferences.notifyOnFailure { model.notifier.requestPermission() }
                    }
                Toggle("Show macOS services in the sidebar", isOn: $preferences.showAppleServices)
            }
            Section {
                LabeledContent("Folder") {
                    HStack {
                        Text(preferences.scriptsFolder.path.replacingOccurrences(of: model.home.path, with: "~"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.canCreateDirectories = true
                            panel.directoryURL = preferences.scriptsFolder
                            if panel.runModal() == .OK, let url = panel.url { model.setScriptsFolder(url) }
                        }
                    }
                }
            } header: {
                Text("Script Library")
            } footer: {
                FormFooter("Cadence lists the files in this folder as scripts.")
            }
            Section {
                Text("Cadence edits standard launchd plists and your crontab. Jobs keep running without Cadence, and you can remove Cadence at any time.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
