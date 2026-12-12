import CadenceCore
import SwiftUI

/// One cron job's details.
struct CronDetailView: View {
    /// The app model.
    var model: AppModel
    /// The job.
    var job: CronJob

    /// Whether the delete confirmation is showing.
    @State private var confirmDelete = false

    /// The header and form.
    var body: some View {
        let schedule = job.schedule
        let runs = model.runs(for: job.command)
        VStack(spacing: 0) {
            DetailHeader(title: schedule.describe(expression: job.expression), subtitle: job.expression) {
                SymbolTile(symbol: "clock.arrow.2.circlepath", tint: job.isEnabled ? .teal : .gray, size: 52)
            } info: {
                Text(job.isEnabled ? "Cron job" : "Cron job · Disabled").foregroundStyle(.secondary)
            } actions: {
                Button("Run Now", systemImage: "play.fill") { model.runNow(job) }
                    .buttonStyle(.borderedProminent)
                Button("Edit", systemImage: "pencil") { model.editor = .cron(job) }
                Button("Delete", systemImage: "trash") { confirmDelete = true }
                Spacer()
                Toggle("Enabled", isOn: Binding(
                    get: { job.isEnabled },
                    set: { enabled in Task { await model.setEnabled(job, enabled) } }
                ))
                .toggleStyle(.switch)
            }
            Divider()

            Form {
                Section("Command") {
                    CommandBlock(text: job.command)
                }
                Section("Schedule") {
                    if job.isEnabled, let next = schedule.nextDate(after: .now) {
                        InfoRow(label: "Next run") {
                            HStack(spacing: 6) {
                                Text(next.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                                Text(next.formatted(.relative(presentation: .named))).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if schedule == .reboot {
                        InfoRow(label: "Runs") { Text("When cron starts, after the Mac boots") }
                    }
                }
                if !runs.isEmpty {
                    Section("Runs from Cadence") {
                        RunHistoryList(model: model, runs: runs)
                    }
                }
                Section {
                    Label {
                        Text("cron runs jobs with a minimal environment and mails output to your local mailbox. To reach protected folders such as Documents, give /usr/sbin/cron Full Disk Access in System Settings › Privacy & Security.")
                    } icon: {
                        Image(systemName: "info.circle")
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .confirmationDialog("Delete this cron job?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { Task { await model.delete(job) } }
        } message: {
            Text(job.line)
        }
    }
}

/// The sheet for creating or editing a cron job.
struct CronEditorView: View {
    /// How the schedule is entered.
    enum Mode: String, CaseIterable {
        /// The point-and-click entry form.
        case simple = "Simple"
        /// Five cron fields as text.
        case expression = "Expression"
    }

    /// The app model.
    var model: AppModel
    /// The job as it was.
    var job: CronJob

    /// The command being edited.
    @State private var command: String
    /// The expression being edited.
    @State private var expression: String
    /// The simple form's entry.
    @State private var entry: CalendarEntry
    /// The input mode.
    @State private var mode: Mode
    /// The save's error.
    @State private var saveError: String?
    /// Closes the sheet.
    @Environment(\.dismiss) private var dismiss

    /// Starts the form from a job.
    ///
    /// - Parameters:
    ///   - model: The app model.
    ///   - job: The job to edit; a negative ID means new.
    init(model: AppModel, job: CronJob) {
        self.model = model
        self.job = job
        // `State(initialValue:)` seeds `@State` from an init argument; the
        // underscore names the wrapper itself rather than its value.
        _command = State(initialValue: job.command)
        _expression = State(initialValue: job.expression)
        let simple = CalendarEntry(cronExpression: job.expression)
        _entry = State(initialValue: simple ?? CalendarEntry(frequency: .daily))
        _mode = State(initialValue: simple == nil ? .expression : .simple)
    }

    /// The form.
    var body: some View {
        let current = mode == .simple ? entry.cronExpression : expression
        let schedule = CronSchedule(expression: current)
        let isNew = job.id < 0
        VStack(spacing: 0) {
            Form {
                Section {
                    TextEditor(text: $command)
                        .font(.body.monospaced())
                        .frame(minHeight: 60)
                        .scrollContentBackground(.hidden)
                        .overlay(alignment: .topLeading) {
                            if command.isEmpty {
                                Text("/usr/local/bin/backup --quiet")
                                    .font(.body.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                } header: {
                    Text(isNew ? "New Cron Job" : "Edit Cron Job")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.bottom, 4)
                } footer: {
                    FormFooter("cron runs this with /bin/sh and a minimal PATH. Use full paths to programs.")
                }

                Section("When") {
                    Picker("Mode", selection: $mode) {
                        ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: mode) {
                        // Carry the schedule across when switching modes, where possible.
                        if mode == .expression {
                            expression = entry.cronExpression
                        } else if let parsed = CalendarEntry(cronExpression: expression) {
                            entry = parsed
                        }
                    }

                    switch mode {
                    case .simple:
                        CalendarEntryRow(entry: $entry)
                    case .expression:
                        MonoField(label: "Expression", text: $expression, prompt: "*/15 * * * *")
                        Text("minute  hour  day  month  weekday — or @hourly, @daily, @weekly, @monthly, @reboot")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    LabeledContent("Means") {
                        Text(schedule.describe(expression: current))
                            .foregroundStyle(schedule == .invalid ? .red : .primary)
                    }
                    if let next = schedule.nextDate(after: .now) {
                        LabeledContent("Next run") { Text(nextRunText(next)) }
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if let saveError {
                    Label(saveError, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .font(.callout)
                        .lineLimit(2)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Create" : "Save") {
                    let updated = CronJob(id: job.id, expression: current, command: oneLine(command), isEnabled: job.isEnabled)
                    Task {
                        do {
                            try await model.save(updated)
                            dismiss()
                        } catch {
                            saveError = error.localizedDescription
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(schedule == .invalid || oneLine(command).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 560, height: 480)
    }

    /// A crontab entry is one line, so newlines become spaces.
    ///
    /// - Parameter text: The command as typed.
    /// - Returns: The command on one line.
    private func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
