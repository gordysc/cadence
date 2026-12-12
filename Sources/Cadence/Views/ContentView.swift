import CadenceCore
import SwiftUI

/// The main window: sidebar, list, and detail.
struct ContentView: View {
    /// The app model. `@Bindable` lets this view make two-way bindings
    /// (`$model.section`) to properties of an `@Observable` object.
    @Bindable var model: AppModel

    /// The window's layout.
    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 280)
        } content: {
            ListColumn(model: model)
                .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 480)
        } detail: {
            DetailColumn(model: model)
        }
        .searchable(text: $model.searchText, placement: .sidebar, prompt: "Filter")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await model.refreshAll() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Reload jobs, cron and scripts (⌘R)")

                Menu {
                    Button("Launch Agent…", systemImage: "person.crop.circle.badge.clock") { model.newJob() }
                    Button("Cron Job…", systemImage: "clock.arrow.2.circlepath") { model.newCronJob() }
                    Button("Script…", systemImage: "scroll") { model.editor = .newScript }
                } label: {
                    Label("New", systemImage: "plus")
                } primaryAction: {
                    // Clicking the button itself makes the kind of thing the section shows.
                    switch model.section {
                    case .cron: model.newCronJob()
                    case .scripts: model.editor = .newScript
                    default: model.newJob()
                    }
                }
                .help("New job or script")
            }
        }
        // Changing section clears the selection and the filter.
        .onChange(of: model.section) {
            model.selection = nil
            model.searchText = ""
            if model.section == .apple && model.appleJobs.isEmpty { model.loadAppleJobs() }
            if model.section == .loginItems && model.loginItems == nil {
                Task { await model.loadLoginItems() }
            }
        }
        .sheet(item: $model.editor) { editor in
            switch editor {
            case .job(let draft, let original):
                JobEditorView(model: model, draft: draft, original: original)
            case .cron(let job):
                CronEditorView(model: model, job: job)
            case .newScript:
                NewScriptSheet(model: model)
            }
        }
        // `Binding(get:set:)` adapts the optional message to the Bool the alert wants.
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

/// The sidebar of sections.
struct SidebarView: View {
    /// The app model.
    @Bindable var model: AppModel

    /// The list of sections, with counts.
    var body: some View {
        // `List(selection:)` with `.tag`s on rows makes a selectable sidebar.
        List(selection: Binding(get: { model.section }, set: { if let new = $0 { model.section = new } })) {
            Section("Overview") {
                row(.upNext, count: nil)
                row(.attention, count: model.failingJobs.count)
            }
            Section("Yours") {
                row(.agents, count: model.userJobs.count)
                row(.cron, count: model.crontab.jobs.count)
                row(.scripts, count: model.scripts.count)
            }
            Section("System") {
                row(.loginItems, count: nil)
                row(.global, count: model.globalJobs.count)
                if model.preferences.showAppleServices {
                    row(.apple, count: nil)
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// One sidebar row.
    ///
    /// - Parameters:
    ///   - section: The destination.
    ///   - count: A badge number, or `nil` for none.
    /// - Returns: The row.
    private func row(_ section: SidebarSection, count: Int?) -> some View {
        Label(section.title, systemImage: section.symbol)
            // A zero badge is hidden automatically.
            .badge(count ?? 0)
            .tag(section)
    }
}

/// The middle column: the list for the chosen section.
struct ListColumn: View {
    /// The app model.
    @Bindable var model: AppModel

    /// The section's list.
    var body: some View {
        Group {
            switch model.section {
            case .upNext:
                UpNextView(model: model)
            case .attention:
                JobListView(model: model, jobs: model.failingJobs,
                            empty: EmptyState(symbol: "checkmark.seal", title: "All Clear",
                                              message: "No job's last run failed."))
            case .agents:
                JobListView(model: model, jobs: model.userJobs,
                            empty: EmptyState(symbol: "person.crop.circle.badge.clock", title: "No Launch Agents",
                                              message: "Launch agents run commands and scripts on a schedule while you're logged in.",
                                              action: ("New Launch Agent", { model.newJob() })))
            case .cron:
                CronListView(model: model)
            case .scripts:
                ScriptListView(model: model)
            case .loginItems:
                LoginItemsListView(model: model)
            case .global:
                JobListView(model: model, jobs: model.globalJobs,
                            empty: EmptyState(symbol: "shippingbox", title: "None Installed",
                                              message: "Apps that install agents or daemons in /Library show up here."))
            case .apple:
                JobListView(model: model, jobs: model.appleJobs,
                            empty: EmptyState(symbol: "apple.logo", title: "Loading…", message: ""))
            }
        }
        .navigationTitle(model.section.title)
    }
}

/// The right column: details of the selection.
struct DetailColumn: View {
    /// The app model.
    @Bindable var model: AppModel

    /// The detail view, or a placeholder.
    var body: some View {
        // `if case let` matches the enum and binds its value in one step.
        if case .job(let id)? = model.selection, let job = model.job(id: id) {
            JobDetailView(model: model, job: job)
                // A new identity per job resets the detail's tab and log state.
                .id(job.id)
        } else if case .cron(let id)? = model.selection, let job = model.crontab.jobs.first(where: { $0.id == id }) {
            CronDetailView(model: model, job: job)
                .id(job.id)
        } else if case .script(let path)? = model.selection, let script = model.scripts.first(where: { $0.id == path }) {
            ScriptDetailView(model: model, script: script)
                .id(script.id)
        } else if case .loginItem(let id)? = model.selection, let item = model.loginItem(id: id) {
            LoginItemDetailView(model: model, item: item)
        } else {
            EmptyState(symbol: "clock.badge.checkmark", title: "Cadence", message: "Select something to see its details.")
        }
    }
}
