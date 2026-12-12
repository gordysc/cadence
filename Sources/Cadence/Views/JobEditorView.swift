import AppKit
import CadenceCore
import SwiftUI

/// The sheet for creating or editing a launch agent.
struct JobEditorView: View {
    /// The app model.
    var model: AppModel
    /// The form's working copy. `@State` because the sheet owns its edits
    /// until you press Save.
    @State var draft: JobDraft
    /// The job being edited, or `nil` for a new one.
    var original: LaunchJob?

    /// Whether you've typed a label yourself. Until then, the label follows the name.
    @State private var labelEdited = false
    /// Whether the save is in progress.
    @State private var saving = false
    /// The save's error, if it failed.
    @State private var saveError: String?
    /// Closes the sheet. `@Environment` reads values SwiftUI passes down the view tree.
    @Environment(\.dismiss) private var dismiss

    /// The form and its buttons.
    var body: some View {
        let problems = draft.problems(takenLabels: takenLabels)
        VStack(spacing: 0) {
            Form {
                identity
                action
                triggers
                environment
                output
            }
            .formStyle(.grouped)

            Divider()
            HStack(alignment: .firstTextBaseline) {
                // The first problem only, so the footer stays one line.
                if let message = saveError ?? problems.first {
                    Label(message, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(saveError == nil ? Color.secondary : Color.red)
                        .lineLimit(2)
                        .font(.callout)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(original == nil ? "Create" : "Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!problems.isEmpty || saving)
            }
            .padding(16)
        }
        .frame(width: 620, height: 720)
        .onChange(of: draft.name) {
            // New jobs get a label from the name until you edit the label.
            guard original == nil, !labelEdited else { return }
            let oldLog = JobDraft.logPath(for: draft.label, home: model.home)
            draft.label = JobDraft.label(forName: draft.name)
            followLabel(oldLog: oldLog)
        }
        .onAppear {
            if original == nil {
                draft.label = JobDraft.label(forName: draft.name)
                draft.standardOutPath = JobDraft.logPath(for: draft.label, home: model.home)
                draft.standardErrorPath = draft.standardOutPath
            }
        }
    }

    /// Labels other jobs use, so the form can catch a clash.
    private var takenLabels: Set<String> {
        Set(model.userJobs.map(\.label)).subtracting([original?.label].compactMap { $0 })
    }

    /// Keeps the default log path in step with the label.
    ///
    /// - Parameter oldLog: The default path for the previous label.
    private func followLabel(oldLog: String) {
        let newLog = JobDraft.logPath(for: draft.label, home: model.home)
        if draft.standardOutPath == oldLog { draft.standardOutPath = newLog }
        if draft.standardErrorPath == oldLog { draft.standardErrorPath = newLog }
    }

    /// Writes the job and closes the sheet, or shows the error.
    private func save() {
        saving = true
        Task {
            // `defer` resets the flag whether the save succeeds or throws.
            defer { saving = false }
            do {
                try await model.save(draft, original: original)
                dismiss()
            } catch {
                saveError = error.localizedDescription
            }
        }
    }

    // MARK: Sections

    /// Name and label.
    private var identity: some View {
        Section {
            TextField("Name", text: $draft.name, prompt: Text("Back up Documents"))
            MonoField(label: "Label", text: Binding(
                get: { draft.label },
                set: { new in
                    let oldLog = JobDraft.logPath(for: draft.label, home: model.home)
                    labelEdited = true
                    draft.label = new
                    followLabel(oldLog: oldLog)
                }
            ))
        } header: {
            Text(original == nil ? "New Launch Agent" : "Edit Launch Agent")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.bottom, 4)
        } footer: {
            FormFooter("The label is launchd's unique ID for the job. Cadence saves the job to ~/Library/LaunchAgents/\(draft.label).plist.")
        }
    }

    /// What the job runs.
    private var action: some View {
        Section("Runs") {
            Picker("Run", selection: $draft.action) {
                Text("Shell command").tag(JobDraft.Action.command)
                Text("Program or script").tag(JobDraft.Action.program)
            }
            .pickerStyle(.segmented)

            switch draft.action {
            case .command:
                TextEditor(text: $draft.command)
                    .font(.body.monospaced())
                    .frame(minHeight: 60)
                    .scrollContentBackground(.hidden)
                    .overlay(alignment: .topLeading) {
                        if draft.command.isEmpty {
                            Text("rsync -a ~/Documents /Volumes/Backup/")
                                .font(.body.monospaced())
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
                Text("Runs with /bin/zsh -c, so pipes, && and ~ work.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .program:
                HStack {
                    MonoField(label: "Program", text: $draft.program, prompt: "/path/to/script.sh")
                    Button("Choose…") {
                        if let url = choose(directories: false) { draft.program = url.path }
                    }
                }
                if !model.scripts.isEmpty {
                    Menu("From Script Library") {
                        ForEach(model.scripts) { script in
                            Button(script.name) { draft.program = script.url.path }
                        }
                    }
                    .fixedSize()
                }
                LabeledContent("Arguments") {
                    TextEditor(text: Binding(
                        get: { draft.arguments.joined(separator: "\n") },
                        set: { draft.arguments = $0.isEmpty ? [] : $0.components(separatedBy: "\n") }
                    ))
                    .font(.body.monospaced())
                    .frame(minHeight: 44)
                }
                Text("One argument per line.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// When the job runs.
    private var triggers: some View {
        Section {
            Toggle("At set times", isOn: $draft.atTimes)
            if draft.atTimes {
                ForEach($draft.calendarEntries) { $entry in
                    CalendarEntryRow(entry: $entry) {
                        draft.calendarEntries.removeAll { $0.id == entry.id }
                    }
                }
                ForEach(Array(draft.customCalendar.enumerated()), id: \.offset) { index, rule in
                    HStack {
                        Label(rule.describe() ?? "Custom calendar rule", systemImage: "calendar")
                        Spacer()
                        Button("Remove", systemImage: "minus.circle.fill") { draft.customCalendar.remove(at: index) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Add Time", systemImage: "plus") {
                    draft.calendarEntries.append(CalendarEntry(frequency: .daily))
                }
                .buttonStyle(.borderless)
            }

            Toggle("Repeat on an interval", isOn: $draft.repeats)
            if draft.repeats {
                HStack {
                    Text("Every")
                    TextField("Amount", value: $draft.intervalAmount, format: .number)
                        .labelsHidden()
                        .frame(width: 60)
                        .multilineTextAlignment(.trailing)
                    Stepper("Amount", value: $draft.intervalAmount, in: 1...10_000)
                        .labelsHidden()
                    Picker("Unit", selection: $draft.intervalUnit) {
                        ForEach(JobDraft.IntervalUnit.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }

            Toggle("When a path changes", isOn: $draft.onPathChange)
            if draft.onPathChange {
                ForEach(draft.watchPaths.indices, id: \.self) { index in
                    HStack {
                        TextField("Path", text: $draft.watchPaths[index], prompt: Text("~/Downloads"))
                            .font(.body.monospaced())
                        Button("Remove", systemImage: "minus.circle.fill") { draft.watchPaths.remove(at: index) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Add Path…", systemImage: "plus") {
                    if let url = choose(directories: true) { draft.watchPaths.append(url.path) }
                }
                .buttonStyle(.borderless)
            }

            Toggle("At login", isOn: $draft.runAtLoad)
            Toggle("Keep running (restart if it quits)", isOn: $draft.keepAlive)
        } header: {
            Text("When")
        } footer: {
            schedulePreview
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// "Next run: …" or "Runs only when started", under the triggers.
    @ViewBuilder
    private var schedulePreview: some View {
        let schedule = Schedule(plist: draft.apply(to: [:]))
        HStack(spacing: 4) {
            Image(systemName: "clock")
            if let next = schedule.nextDate(after: .now) {
                Text("Next run \(nextRunText(next)).")
            } else if schedule.isOnDemand {
                Text("No trigger: the job runs only when you press Run Now.")
            } else {
                Text(schedule.summary() + ".")
            }
        }
        .foregroundStyle(.secondary)
    }

    /// Working folder and environment variables.
    private var environment: some View {
        Section("Environment") {
            HStack {
                MonoField(label: "Working folder", text: $draft.workingDirectory, prompt: "/")
                Button("Choose…") {
                    if let url = choose(directories: true) { draft.workingDirectory = url.path }
                }
            }
            ForEach($draft.environment) { $variable in
                HStack {
                    TextField("Name", text: $variable.name, prompt: Text("NAME"))
                        .labelsHidden()
                        .frame(width: 140)
                    TextField("Value", text: $variable.value)
                        .labelsHidden()
                    Button("Remove", systemImage: "minus.circle.fill") {
                        draft.environment.removeAll { $0.id == variable.id }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .font(.body.monospaced())
            }
            Button("Add Variable", systemImage: "plus") {
                draft.environment.append(JobDraft.Variable(name: "", value: ""))
            }
            .buttonStyle(.borderless)
        }
    }

    /// Where output goes.
    private var output: some View {
        Section {
            MonoField(label: "Output", text: $draft.standardOutPath, prompt: "Not saved")
            MonoField(label: "Errors", text: $draft.standardErrorPath, prompt: "Not saved")
        } header: {
            Text("Log")
        } footer: {
            FormFooter("Cadence's Log tab shows these files.")
        }
    }

    /// Shows an Open panel.
    ///
    /// - Parameter directories: `true` to pick a folder, `false` for a file.
    /// - Returns: The chosen URL, or `nil` if you cancel.
    private func choose(directories: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !directories
        panel.canChooseDirectories = directories
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// One editable time: frequency, time, and days.
struct CalendarEntryRow: View {
    /// The entry. `@Binding` edits the parent's copy in place.
    @Binding var entry: CalendarEntry
    /// Removes the row, or `nil` to hide the button.
    var onRemove: (() -> Void)?

    /// The row.
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Repeat", selection: $entry.frequency) {
                    ForEach(CalendarEntry.Frequency.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()

                switch entry.frequency {
                case .hourly:
                    Text("at minute")
                    Stepper(value: $entry.minute, in: 0...59) {
                        Text(":" + String(format: "%02d", entry.minute)).monospacedDigit()
                    }
                case .monthly:
                    Text("on day")
                    Stepper(value: $entry.day, in: 1...31) {
                        Text("\(entry.day)").monospacedDigit().frame(minWidth: 20)
                    }
                    Text("at")
                    timePicker
                case .daily, .weekly:
                    Text("at")
                    timePicker
                }
                Spacer()
                if let onRemove {
                    Button("Remove", systemImage: "minus.circle.fill", action: onRemove)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                }
            }
            if entry.frequency == .weekly {
                WeekdayPicker(selection: $entry.weekdays)
            }
            if entry.frequency == .monthly && entry.day > 28 {
                Text("Months without day \(entry.day) are skipped.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// A time-of-day picker bound to the entry's hour and minute.
    private var timePicker: some View {
        // `DatePicker` edits a `Date`, so this binding converts between a
        // date today and the entry's hour and minute.
        DatePicker("Time", selection: Binding(
            get: { Calendar.current.date(bySettingHour: entry.hour, minute: entry.minute, second: 0, of: .now) ?? .now },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                entry.hour = parts.hour ?? 0
                entry.minute = parts.minute ?? 0
            }
        ), displayedComponents: .hourAndMinute)
        .labelsHidden()
        .fixedSize()
    }
}

/// Seven toggle buttons, Monday first.
struct WeekdayPicker: View {
    /// The chosen days, 0–6 from Sunday.
    @Binding var selection: Set<Int>

    /// The buttons.
    var body: some View {
        HStack(spacing: 4) {
            ForEach(CalendarRule.orderedWeekdays(Set(0...6)), id: \.self) { day in
                let on = selection.contains(day)
                Button {
                    // Toggle membership in the set.
                    if on { selection.remove(day) } else { selection.insert(day) }
                } label: {
                    Text(CalendarRule.shortWeekdayNames[day])
                        .font(.callout.weight(.medium))
                        .frame(width: 40, height: 24)
                        .background(on ? Color.accentColor : Color.secondary.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .foregroundStyle(on ? Color.white : Color.primary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Menu("Presets") {
                Button("Weekdays") { selection = Set(1...5) }
                Button("Weekends") { selection = [0, 6] }
                Button("Every day") { selection = Set(0...6) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }
}

/// A text field with a plain label and a monospaced value, for paths and IDs.
struct MonoField: View {
    /// The label on the left.
    var label: String
    /// The text being edited.
    @Binding var text: String
    /// Grey placeholder text.
    var prompt: String = ""

    /// The field.
    var body: some View {
        // `LabeledContent` keeps the label in the system font; only the value is monospaced.
        LabeledContent(label) {
            TextField(label, text: $text, prompt: Text(prompt))
                .labelsHidden()
                .font(.body.monospaced())
        }
    }
}

/// Grey, leading-aligned explanation text under a form section.
struct FormFooter: View {
    /// The text.
    var text: String

    /// Makes a footer.
    ///
    /// - Parameter text: The text.
    init(_ text: String) {
        self.text = text
    }

    /// The footer.
    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
