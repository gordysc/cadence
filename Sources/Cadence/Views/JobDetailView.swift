import AppKit
import CadenceCore
import SwiftUI

/// Everything about one launchd job.
struct JobDetailView: View {
    /// The tabs under the header.
    enum Tab: String, CaseIterable {
        /// Schedule, command and files.
        case overview = "Overview"
        /// The job's output.
        case log = "Log"
        /// The raw plist.
        case plist = "Plist"
    }

    /// The app model.
    @Bindable var model: AppModel
    /// The job.
    var job: LaunchJob

    /// The chosen tab. `@State` is view-local storage that survives re-renders.
    /// A `-tab Log` launch argument picks the first tab, for screenshots.
    @State private var tab = Tab(rawValue: UserDefaults.standard.string(forKey: "tab") ?? "") ?? .overview
    /// launchd's run count and state, refreshed while the view is open.
    @State private var detail: LaunchctlOutput.Detail?
    /// Whether the delete confirmation is showing.
    @State private var confirmDelete = false

    /// The header, tabs and content.
    var body: some View {
        let state = model.state(of: job)
        VStack(spacing: 0) {
            header(state: state)
            Picker("View", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 300)
            .padding(.bottom, 12)
            Divider()
            switch tab {
            case .overview: overview(state: state)
            case .log: LogView(model: model, paths: logPaths, canClear: model.canEdit(job))
            case .plist: PlistView(url: job.url)
            }
        }
        // `.task(id:)` restarts when the state changes, and is cancelled
        // when the view goes away, which ends the loop.
        .task(id: state) {
            while !Task.isCancelled {
                detail = await Launchctl.detail(job)
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .confirmationDialog("Move “\(job.displayName)” to the Trash?", isPresented: $confirmDelete) {
            Button("Move to Trash", role: .destructive) { Task { await model.delete(job) } }
        } message: {
            Text("Cadence unloads the job first. You can get the plist back from the Trash.")
        }
    }

    /// Icon, name, state and the main buttons.
    ///
    /// - Parameter state: The job's state.
    /// - Returns: The header.
    private func header(state: JobState) -> some View {
        DetailHeader(title: job.displayName, subtitle: job.label) {
            JobIcon(job: job, size: 52)
        } info: {
            StateBadge(state: state)
            Text(job.domain.title).foregroundStyle(.secondary)
        } actions: {
            if model.canControl(job) {
                if case .running = state {
                    Button("Stop", systemImage: "stop.fill") { Task { await model.stop(job) } }
                } else {
                    Button("Run Now", systemImage: "play.fill") { Task { await model.runNow(job) } }
                        .buttonStyle(.borderedProminent)
                        .disabled(state == .disabled)
                }
            }
            if model.canEdit(job) {
                Button("Edit", systemImage: "pencil") { model.edit(job) }
            }
            Menu {
                JobMenu(model: model, job: job)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            Spacer()
            if model.canControl(job) {
                // A toggle bound through a custom Binding: reading shows the
                // state, writing calls the action.
                Toggle("Enabled", isOn: Binding(
                    get: { state != .disabled },
                    set: { enabled in Task { await model.setEnabled(job, enabled) } }
                ))
                .toggleStyle(.switch)
                .help(state == .disabled ? "Enable this job" : "Disable this job")
            }
        }
    }

    /// The Overview tab.
    ///
    /// - Parameter state: The job's state.
    /// - Returns: A grouped form.
    private func overview(state: JobState) -> some View {
        let schedule = job.schedule
        return Form {
            Section("Schedule") {
                InfoRow(label: "Runs") {
                    Text(schedule.summary(isDaemon: job.domain.isDaemon))
                }
                if state != .disabled, let next = schedule.nextDate(after: .now) {
                    InfoRow(label: "Next run") {
                        HStack(spacing: 6) {
                            Text(next.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                            Text(next.formatted(.relative(presentation: .named)))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(schedule.watchPaths, id: \.self) { path in
                    PathRow(label: "Watches", path: path, model: model)
                }
                if !model.canControl(job) {
                    Label(job.domain.isDaemon
                          ? "Daemons run as root. Changing them needs an administrator, so Cadence only shows them."
                          : "This is part of macOS. Cadence shows it but doesn't change it.",
                          systemImage: "lock")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Command") {
                CommandBlock(text: job.shellCommand ?? shellLine(job.commandLine))
                if let directory = job.workingDirectory {
                    PathRow(label: "Working folder", path: directory, model: model)
                }
                if let missing = missingExecutable {
                    Label("\(missing) doesn't exist, so launchd can't start this job.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            Section("Status") {
                InfoRow(label: "State") { Text(detail?.state?.capitalized ?? state.title) }
                if let runs = detail?.runs {
                    InfoRow(label: "Runs since loaded") { Text("\(runs)") }
                }
                if let last = detail?.lastExitCode {
                    InfoRow(label: "Last exit") { Text(exitText(last)) }
                }
            }

            if !job.environment.isEmpty {
                Section("Environment") {
                    ForEach(job.environment.sorted(by: { $0.key < $1.key }), id: \.key) { name, value in
                        InfoRow(label: name) {
                            Text(value).font(.callout.monospaced()).lineLimit(3).truncationMode(.middle)
                        }
                    }
                }
            }

            Section("Files") {
                PathRow(label: "Plist", path: job.url.path, model: model)
                if let out = job.standardOutPath { PathRow(label: "Output", path: out, model: model) }
                if let err = job.standardErrorPath, err != job.standardOutPath {
                    PathRow(label: "Errors", path: err, model: model)
                }
                if job.standardOutPath == nil && job.standardErrorPath == nil {
                    Text("This job doesn't save its output. Edit it and set a log file to see what it prints.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    /// The job's log files, without duplicates.
    private var logPaths: [String] {
        // `compactMap` drops the nils; the filter removes a repeated path.
        let paths = [job.standardOutPath, job.standardErrorPath].compactMap { $0 }
        return paths.enumerated().filter { index, path in !paths[..<index].contains(path) }.map(\.element)
    }

    /// The executable's path if it's an absolute path that doesn't exist.
    private var missingExecutable: String? {
        guard let path = job.executable, path.hasPrefix("/"),
              !FileManager.default.fileExists(atPath: path) else { return nil }
        return path
    }

    /// launchd's last-exit text in words.
    ///
    /// - Parameter text: A number or "(never exited)".
    /// - Returns: The description.
    private func exitText(_ text: String) -> String {
        // `Int(text)` fails for "(never exited)", which then shows as is.
        guard let code = Int(text) else { return text.trimmingCharacters(in: CharacterSet(charactersIn: "()")).capitalized }
        return code == 0 ? "Succeeded" : LaunchctlOutput.describeExit(code)
    }
}

/// The raw plist as XML, read-only.
struct PlistView: View {
    /// The plist file.
    var url: URL

    /// The text, in a scroll view.
    var body: some View {
        // Converting to XML shows binary plists readably too.
        let text = (try? PlistCoding.encode(PlistCoding.decode(Data(contentsOf: url))))
            .map { String(decoding: $0, as: UTF8.self) } ?? "Couldn't read \(url.path)."
        ScrollView {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
    }
}

/// The tail of a job's log files, updating live.
struct LogView: View {
    /// The app model.
    var model: AppModel
    /// The log files.
    var paths: [String]
    /// Whether the Clear button shows. Only for your own jobs.
    var canClear: Bool

    /// The file shown.
    @State private var path: String?
    /// The text shown: the last 64 KB.
    @State private var text = ""

    /// The most bytes read from the end of the file.
    private let tailBytes: UInt64 = 64 * 1_024

    /// The log, or a note that there isn't one.
    var body: some View {
        if paths.isEmpty {
            EmptyState(symbol: "doc.text.magnifyingglass", title: "No Log File",
                       message: "This job doesn't send its output anywhere. Set StandardOutPath to keep it.")
        } else {
            VStack(spacing: 0) {
                HStack {
                    if paths.count > 1 {
                        Picker("File", selection: $path) {
                            ForEach(paths, id: \.self) { Text(URL(filePath: $0).lastPathComponent).tag(Optional($0)) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    } else {
                        Text(URL(filePath: paths[0]).lastPathComponent).font(.callout.weight(.medium))
                    }
                    Spacer()
                    Button("Open in Console") {
                        NSWorkspace.shared.open([URL(filePath: current)],
                                                withApplicationAt: URL(filePath: "/System/Applications/Utilities/Console.app"),
                                                configuration: NSWorkspace.OpenConfiguration())
                    }
                    if canClear {
                        Button("Clear") {
                            // Truncating keeps the file (and launchd's open handle) valid.
                            try? FileHandle(forWritingTo: URL(filePath: current)).truncate(atOffset: 0)
                            text = ""
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
                TerminalText(text: text, placeholder: "The log is empty.")
            }
            .task(id: current) {
                while !Task.isCancelled {
                    let latest = readTail(current)
                    if latest != text { text = latest }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    /// The file being shown: the picked one, or the first.
    private var current: String { path ?? paths[0] }

    /// Reads the end of a file.
    ///
    /// - Parameter path: The file.
    /// - Returns: Up to ``tailBytes`` of its end, starting at a whole line.
    private func readTail(_ path: String) -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > tailBytes ? size - tailBytes : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        // A cut mid-file starts mid-line; drop that partial line.
        if start > 0, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        return text
    }
}
