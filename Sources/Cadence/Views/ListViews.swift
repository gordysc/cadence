import CadenceCore
import SwiftUI

/// A list of launchd jobs.
struct JobListView: View {
    /// The app model.
    @Bindable var model: AppModel
    /// The jobs to list.
    var jobs: [LaunchJob]
    /// What to show when there are none.
    var empty: EmptyState

    /// The list, or the empty state.
    var body: some View {
        let shown = model.filtered(jobs) { "\($0.displayName) \($0.label) \($0.commandLine.joined(separator: " "))" }
        if jobs.isEmpty {
            empty
        } else {
            List(selection: $model.selection) {
                ForEach(shown) { job in
                    JobRow(job: job, state: model.state(of: job))
                        .tag(Selection.job(job.id))
                        .contextMenu { JobMenu(model: model, job: job) }
                }
            }
            .overlay {
                if shown.isEmpty {
                    ContentUnavailableView.search(text: model.searchText)
                }
            }
        }
    }
}

/// One job in a list: icon, name, schedule, state.
struct JobRow: View {
    /// The job.
    var job: LaunchJob
    /// Its state.
    var state: JobState

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            JobIcon(job: job)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(job.schedule.summary(isDaemon: job.domain.isDaemon))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            StateDot(state: state)
        }
        .padding(.vertical, 3)
        .opacity(state == .disabled ? 0.55 : 1)
    }
}

/// The actions for a job, shared by context menus and the detail's "…" menu.
struct JobMenu: View {
    /// The app model.
    var model: AppModel
    /// The job.
    var job: LaunchJob

    /// The menu items.
    var body: some View {
        let state = model.state(of: job)
        if model.canControl(job) {
            Button("Run Now", systemImage: "play.fill") { Task { await model.runNow(job) } }
                .disabled(state == .disabled)
            if case .running = state {
                Button("Stop", systemImage: "stop.fill") { Task { await model.stop(job) } }
            }
            Button(state == .disabled ? "Enable" : "Disable",
                   systemImage: state == .disabled ? "checkmark.circle" : "pause.circle") {
                Task { await model.setEnabled(job, state == .disabled) }
            }
            Divider()
        }
        if model.canEdit(job) {
            Button("Edit…", systemImage: "pencil") { model.edit(job) }
        }
        Button("Show Plist in Finder", systemImage: "folder") { model.reveal(job.url.path) }
        Button("Open Plist in Editor", systemImage: "doc.text") { model.openPlist(job) }
        Button("Copy Label", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(job.label, forType: .string)
        }
        if model.canEdit(job) {
            Divider()
            Button("Move to Trash", systemImage: "trash", role: .destructive) { Task { await model.delete(job) } }
        }
    }
}

/// The coming week's runs, grouped by day.
struct UpNextView: View {
    /// The app model.
    @Bindable var model: AppModel

    /// The timeline.
    var body: some View {
        // `TimelineView` re-renders every minute, so "in 5 min" stays true.
        TimelineView(.everyMinute) { _ in
            let runs = model.filtered(model.upcoming) { $0.title }
            if runs.isEmpty {
                EmptyState(symbol: "calendar.badge.clock", title: "Nothing Scheduled",
                           message: "Jobs that run at set times show up here for the coming week.")
            } else {
                List(selection: $model.selection) {
                    // `Dictionary(grouping:)` buckets runs by day; sorting the
                    // keys keeps the days in order.
                    let days = Dictionary(grouping: runs) { Calendar.current.startOfDay(for: $0.date) }
                    ForEach(days.keys.sorted(), id: \.self) { day in
                        Section(dayTitle(day)) {
                            ForEach(days[day]!) { run in
                                UpcomingRow(run: run, job: job(for: run))
                                    .tag(selection(for: run))
                            }
                        }
                    }
                }
            }
        }
    }

    /// "Today", "Tomorrow", or the weekday and date.
    ///
    /// - Parameter day: The day's start.
    /// - Returns: The section title.
    private func dayTitle(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInTomorrow(day) { return "Tomorrow" }
        return day.formatted(.dateTime.weekday(.wide).month().day())
    }

    /// The launchd job behind a run, for its icon.
    ///
    /// - Parameter run: The run.
    /// - Returns: The job, or `nil` for cron runs.
    private func job(for run: UpcomingRun) -> LaunchJob? {
        if case .launchd(let id) = run.source { model.job(id: id) } else { nil }
    }

    /// Selecting a run selects its job.
    ///
    /// - Parameter run: The run.
    /// - Returns: The job's selection.
    private func selection(for run: UpcomingRun) -> Selection {
        switch run.source {
        case .launchd(let id): .job(id)
        case .cron(let id): .cron(id)
        }
    }
}

/// One upcoming run: time, icon, name.
struct UpcomingRow: View {
    /// The run.
    var run: UpcomingRun
    /// Its launchd job, or `nil` for cron.
    var job: LaunchJob?

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            Text(run.date.formatted(date: .omitted, time: .shortened))
                .font(.callout.monospacedDigit().weight(.medium))
                .frame(width: 72, alignment: .trailing)
                .foregroundStyle(.secondary)
            // `if let … else` picks the icon per source.
            if let job {
                JobIcon(job: job, size: 22)
            } else {
                SymbolTile(symbol: "clock.arrow.2.circlepath", tint: .teal, size: 22)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(run.title).lineLimit(1).truncationMode(.middle)
                Text(run.schedule).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Your cron jobs.
struct CronListView: View {
    /// The app model.
    @Bindable var model: AppModel

    /// The list, or the empty state.
    var body: some View {
        let jobs = model.filtered(model.crontab.jobs) { "\($0.command) \($0.expression)" }
        if model.crontab.jobs.isEmpty {
            EmptyState(symbol: "clock.arrow.2.circlepath", title: "No Cron Jobs",
                       message: "cron is the classic Unix scheduler. Cadence edits your crontab directly.",
                       action: ("New Cron Job", model.newCronJob))
        } else {
            List(selection: $model.selection) {
                ForEach(jobs) { job in
                    HStack(spacing: 10) {
                        SymbolTile(symbol: "clock.arrow.2.circlepath", tint: job.isEnabled ? .teal : .gray, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(job.command)
                                .font(.callout.monospaced())
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(job.schedule.describe(expression: job.expression))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 3)
                    .opacity(job.isEnabled ? 1 : 0.55)
                    .tag(Selection.cron(job.id))
                    .contextMenu {
                        Button("Run Now", systemImage: "play.fill") { model.runNow(job) }
                        Button(job.isEnabled ? "Disable" : "Enable") { Task { await model.setEnabled(job, !job.isEnabled) } }
                        Button("Edit…", systemImage: "pencil") { model.editor = .cron(job) }
                        // No Delete here: a crontab line has no Trash to come back
                        // from, so deleting stays in the detail pane, which confirms.
                    }
                }
            }
        }
    }
}

/// The script library.
struct ScriptListView: View {
    /// The app model.
    @Bindable var model: AppModel

    /// The list, or the empty state.
    var body: some View {
        let scripts = model.filtered(model.scripts) { "\($0.name) \($0.summary ?? "")" }
        Group {
            if model.scripts.isEmpty {
                EmptyState(symbol: "scroll", title: "No Scripts",
                           message: "Keep your scripts here to run them with one click or put them on a schedule.",
                           action: ("New Script", { model.editor = .newScript }))
            } else {
                List(selection: $model.selection) {
                    ForEach(scripts) { script in
                        ScriptRow(script: script, lastRun: model.runs(for: script.url.path).first)
                            .tag(Selection.script(script.id))
                            .contextMenu {
                                Button("Run", systemImage: "play.fill") { model.run(script) }
                                    .disabled(!script.isExecutable)
                                Button("Schedule…", systemImage: "calendar.badge.plus") { model.newJob(running: script) }
                                Button("Open in Editor", systemImage: "doc.text") { model.openInTextEditor(script.url) }
                                Button("Show in Finder", systemImage: "folder") { model.reveal(script.url.path) }
                                Divider()
                                Button("Move to Trash", systemImage: "trash", role: .destructive) { Task { await model.delete(script) } }
                            }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            // A footer that names the folder, so it's clear where scripts live.
            HStack {
                Image(systemName: "folder")
                Text(model.preferences.scriptsFolder.path.replacingOccurrences(of: model.home.path, with: "~"))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Show") { model.reveal(model.preferences.scriptsFolder.path) }
                    .buttonStyle(.link)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }
}

/// One script: icon, name, description, last result.
struct ScriptRow: View {
    /// The script.
    var script: Script
    /// Its latest run, if any.
    var lastRun: ScriptRun?

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            SymbolTile(symbol: Self.symbol(for: script), tint: Self.tint(for: script), size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(script.name).lineLimit(1)
                Text(script.summary ?? script.interpreter ?? "Script")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let lastRun {
                if !lastRun.isFinished {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: lastRun.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(lastRun.succeeded ? .green : .red)
                        .help(lastRun.succeeded ? "Last run succeeded" : "Last run failed")
                }
            }
        }
        .padding(.vertical, 3)
    }

    /// A symbol for a script's language.
    ///
    /// - Parameter script: The script.
    /// - Returns: An SF Symbol name.
    static func symbol(for script: Script) -> String {
        switch script.interpreter {
        case "python", "python3": "chevron.left.forwardslash.chevron.right"
        case "node", "deno", "bun": "curlybraces"
        case "osascript": "applescript"
        case "swift": "swift"
        default: "terminal"
        }
    }

    /// A colour for a script's language.
    ///
    /// - Parameter script: The script.
    /// - Returns: The tile colour.
    static func tint(for script: Script) -> Color {
        switch script.interpreter {
        case "python", "python3": .blue
        case "node", "deno", "bun": .yellow
        case "ruby": .red
        case "swift": .orange
        case "osascript": .purple
        default: .gray
        }
    }
}
