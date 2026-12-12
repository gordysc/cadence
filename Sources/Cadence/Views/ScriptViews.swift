import AppKit
import CadenceCore
import SwiftUI

/// One script: run it, read its output, edit it, schedule it.
struct ScriptDetailView: View {
    /// The tabs.
    enum Tab: String, CaseIterable {
        /// The latest run's output and the history.
        case runs = "Runs"
        /// The script's text, editable.
        case source = "Source"
    }

    /// The app model.
    var model: AppModel
    /// The script.
    var script: Script

    /// The chosen tab.
    @State private var tab = Tab.runs
    /// The run whose output shows. `nil` means the latest.
    @State private var chosenRun: UUID?

    /// The header, tabs and content.
    var body: some View {
        let runs = model.runs(for: script.url.path)
        let shown = runs.first { $0.id == chosenRun } ?? runs.first
        VStack(spacing: 0) {
            header(running: runs.first.map { !$0.isFinished } ?? false, latest: runs.first)
            if !script.isExecutable {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("This file isn't executable, so it can't run on its own.")
                    Spacer()
                    Button("Make Executable") { Task { await model.makeExecutable(script) } }
                }
                .font(.callout)
                .padding(10)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
            Picker("View", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 240)
            .padding(.bottom, 12)
            Divider()
            switch tab {
            case .runs:
                if let shown {
                    HSplitView {
                        RunOutputView(run: shown)
                            .frame(minWidth: 300)
                        List(runs, selection: Binding(get: { shown.id }, set: { chosenRun = $0 })) { run in
                            RunRow(run: run).tag(run.id)
                        }
                        .frame(minWidth: 170, idealWidth: 200, maxWidth: 260)
                    }
                } else {
                    EmptyState(symbol: "play.circle", title: "Not Run Yet",
                               message: "Press Run to start the script. Its output shows here as it happens.")
                }
            case .source:
                SourceEditor(model: model, script: script)
            }
        }
    }

    /// Icon, name, and buttons.
    ///
    /// - Parameters:
    ///   - running: Whether a run is in progress.
    ///   - latest: The latest run, to stop.
    /// - Returns: The header.
    private func header(running: Bool, latest: ScriptRun?) -> some View {
        DetailHeader(title: script.name, subtitle: nil) {
            SymbolTile(symbol: ScriptRow.symbol(for: script), tint: ScriptRow.tint(for: script), size: 52)
        } info: {
            if let summary = script.summary {
                Text(summary).lineLimit(1)
            }
            Text([script.interpreter, "edited " + script.modified.formatted(.relative(presentation: .named))]
                .compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary)
        } actions: {
            if running, let latest {
                Button("Stop", systemImage: "stop.fill") { model.stop(latest) }
            } else {
                Button("Run", systemImage: "play.fill") { model.run(script) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!script.isExecutable)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            Button("Schedule…", systemImage: "calendar.badge.plus") { model.newJob(running: script) }
            Menu {
                Button("Open in Editor", systemImage: "doc.text") { model.openInTextEditor(script.url) }
                Button("Show in Finder", systemImage: "folder") { model.reveal(script.url.path) }
                Button("Copy Path", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(script.url.path, forType: .string)
                }
                Divider()
                Button("Move to Trash", systemImage: "trash", role: .destructive) { Task { await model.delete(script) } }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }
}

/// A run's output, like a terminal.
struct RunOutputView: View {
    /// The run.
    var run: ScriptRun

    /// The output with a status line.
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if run.isFinished {
                    Image(systemName: run.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(run.succeeded ? .green : .red)
                    Text(run.succeeded ? "Finished" : "Exited with status \(run.exitStatus ?? -1)")
                } else {
                    ProgressView().controlSize(.small)
                    Text("Running…")
                }
                Spacer()
                // `TimelineView` ticks every second while the run is live.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(Duration.seconds(run.duration(now: context.date)).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))
                        .monospacedDigit()
                }
                .foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            Divider()
            TerminalText(text: run.output, placeholder: "No output.")
        }
    }
}

/// One run in a history list.
struct RunRow: View {
    /// The run.
    var run: ScriptRun

    /// The row.
    var body: some View {
        HStack(spacing: 8) {
            if run.isFinished {
                Image(systemName: run.succeeded ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(run.succeeded ? .green : .red)
            } else {
                ProgressView().controlSize(.small)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(run.started.formatted(date: .abbreviated, time: .shortened))
                Text(Duration.seconds(run.duration()).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Runs inside a form, for cron jobs run from Cadence.
struct RunHistoryList: View {
    /// The app model.
    var model: AppModel
    /// The runs.
    var runs: [ScriptRun]

    /// Each run, expandable to its output.
    var body: some View {
        ForEach(runs.prefix(5)) { run in
            DisclosureGroup {
                Text(run.output.isEmpty ? "No output." : run.output)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                RunRow(run: run)
            }
        }
    }
}

/// The script's text, editable in place.
struct SourceEditor: View {
    /// The app model.
    var model: AppModel
    /// The script.
    var script: Script

    /// The text being edited.
    @State private var text = ""
    /// The text as last loaded or saved, to tell if there are changes.
    @State private var saved = ""
    /// The save's error.
    @State private var error: String?

    /// The editor and its bar.
    var body: some View {
        VStack(spacing: 0) {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                // Code shouldn't get curly quotes or autocorrection.
                .autocorrectionDisabled()
                .scrollContentBackground(.hidden)
                .background(Color(nsColor: .textBackgroundColor))
            Divider()
            HStack {
                if let error {
                    Text(error).foregroundStyle(.red)
                } else if text != saved {
                    Text("Edited").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Revert") { text = saved }
                    .disabled(text == saved)
                Button("Save") {
                    do {
                        try model.save(script, source: text)
                        saved = text
                        error = nil
                    } catch {
                        // Inside `catch`, `error` names the thrown error; `self.error` is the @State.
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut("s")
                .disabled(text == saved)
            }
            .font(.callout)
            .padding(10)
        }
        .onAppear {
            text = (try? String(contentsOf: script.url, encoding: .utf8)) ?? ""
            saved = text
        }
    }
}

/// The sheet that makes a new script from a template.
struct NewScriptSheet: View {
    /// The app model.
    var model: AppModel

    /// The file name.
    @State private var name = ""
    /// The description comment.
    @State private var summary = ""
    /// The creation error.
    @State private var error: String?
    /// Closes the sheet.
    @Environment(\.dismiss) private var dismiss

    /// The form.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    TextField("File name", text: $name, prompt: Text("backup.sh"))
                    TextField("Description", text: $summary, prompt: Text("Backs up my documents"))
                } header: {
                    Text("New Script")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.bottom, 4)
                } footer: {
                    FormFooter("Cadence makes an executable zsh script in your library. Change the #! line to use another language.")
                }
            }
            .formStyle(.grouped)
            HStack {
                if let error {
                    Text(error).foregroundStyle(.red).font(.callout)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") {
                    do {
                        try model.createScript(name: name.trimmingCharacters(in: .whitespaces),
                                               description: summary.isEmpty ? "Describe what this script does." : summary)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || name.contains("/"))
            }
            .padding(16)
        }
        .frame(width: 460, height: 280)
    }
}
