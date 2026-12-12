import Foundation

/// The editor's working copy of a launchd job, as form fields.
///
/// A draft starts from an existing plist (or a blank one) and writes back
/// with ``apply(to:)``. It only touches the keys the form shows; every other
/// key in the original plist is kept as it was.
public struct JobDraft: Equatable, Sendable {
    /// What the job runs.
    public enum Action: String, CaseIterable, Hashable, Sendable {
        /// A line of shell, run with `/bin/zsh -c`.
        case command
        /// An executable file plus arguments.
        case program
    }

    /// The unit for a repeating interval.
    public enum IntervalUnit: Int, CaseIterable, Hashable, Sendable {
        /// 60 seconds.
        case minutes = 60
        /// 3,600 seconds.
        case hours = 3_600
        /// 86,400 seconds.
        case days = 86_400

        /// The plural name, for pickers.
        public var title: String {
            switch self {
            case .minutes: "minutes"
            case .hours: "hours"
            case .days: "days"
            }
        }
    }

    /// One environment variable. A struct with an ID, rather than a
    /// dictionary, so the form keeps the rows in order and can edit names.
    public struct Variable: Identifiable, Hashable, Sendable {
        /// A stable ID for SwiftUI's `ForEach`.
        public var id = UUID()
        /// The variable's name.
        public var name: String
        /// The variable's value.
        public var value: String

        /// Makes a variable.
        ///
        /// - Parameters:
        ///   - name: The name.
        ///   - value: The value.
        public init(name: String, value: String) {
            self.name = name
            self.value = value
        }
    }

    /// The shells Cadence recognises in `<shell> -c "<command>"` jobs.
    public static let shells: Set<String> = ["/bin/zsh", "/bin/bash", "/bin/sh"]
    /// The plist key where Cadence keeps a job's friendly name. launchd ignores keys it doesn't know.
    public static let nameKey = "CadenceName"
    /// The label prefix for jobs Cadence creates.
    public static let labelPrefix = "local.cadence."

    /// A friendly name, shown instead of the label. Optional.
    public var name: String
    /// The launchd label: a unique, reverse-DNS style ID.
    public var label: String
    /// Whether the job runs a shell command or a program.
    public var action: Action
    /// The shell command, when ``action`` is `.command`.
    public var command: String
    /// The executable's path, when ``action`` is `.program`.
    public var program: String
    /// The program's arguments, one per element.
    public var arguments: [String]

    /// Start when the job loads: at login.
    public var runAtLoad: Bool
    /// Start every ``intervalAmount`` ``intervalUnit``s.
    public var repeats: Bool
    /// How many units between runs.
    public var intervalAmount: Int
    /// The unit of the interval.
    public var intervalUnit: IntervalUnit
    /// Start at the times in ``calendarEntries`` and ``customCalendar``.
    public var atTimes: Bool
    /// Times the form can edit.
    public var calendarEntries: [CalendarEntry]
    /// Calendar rules from the original plist that the form can't edit. Kept,
    /// shown as text, and removable.
    public var customCalendar: [CalendarRule]
    /// Start when one of ``watchPaths`` changes.
    public var onPathChange: Bool
    /// The paths to watch.
    public var watchPaths: [String]
    /// Restart the job whenever it exits.
    public var keepAlive: Bool
    /// The original `KeepAlive` dictionary, written back unchanged while ``keepAlive`` stays on.
    var originalKeepAlive: PlistValue?
    /// A `StartInterval` in seconds that isn't a whole number of minutes. Kept while ``repeats`` stays on.
    var originalIntervalSeconds: Int?

    /// The folder to run in. Empty means launchd's default, `/`.
    public var workingDirectory: String
    /// Extra environment variables.
    public var environment: [Variable]
    /// Where standard output goes. Empty means nowhere.
    public var standardOutPath: String
    /// Where standard error goes. Empty means nowhere.
    public var standardErrorPath: String

    /// A blank draft for a new job.
    ///
    /// - Parameters:
    ///   - home: Your home folder, for the log path.
    ///   - path: The `PATH` to give the job. launchd's default PATH lacks
    ///     Homebrew and other tools a shell would find.
    /// - Returns: A draft that runs a command every day at 9:00 AM.
    public static func newJob(home: URL, path: String) -> JobDraft {
        var draft = JobDraft(job: nil)
        draft.atTimes = true
        draft.calendarEntries = [CalendarEntry(frequency: .daily, minute: 0, hour: 9)]
        draft.environment = [Variable(name: "PATH", value: path)]
        draft.standardOutPath = home.appending(path: "Library/Logs/Cadence/untitled.log").path
        draft.standardErrorPath = draft.standardOutPath
        return draft
    }

    /// The log path Cadence uses for a label.
    ///
    /// - Parameters:
    ///   - label: The job's label.
    ///   - home: Your home folder.
    /// - Returns: `~/Library/Logs/Cadence/<label>.log`.
    public static func logPath(for label: String, home: URL) -> String {
        home.appending(path: "Library/Logs/Cadence/\(label).log").path
    }

    /// Turns a name into a label: "Back up Photos" → "local.cadence.back-up-photos".
    ///
    /// - Parameter name: The friendly name.
    /// - Returns: A label made of lowercase letters, digits and dashes.
    public static func label(forName name: String) -> String {
        let slug = name.lowercased()
            .map { $0.isLetter || $0.isNumber ? String($0) : "-" }
            .joined()
            .split(separator: "-")
            .joined(separator: "-")
        return labelPrefix + (slug.isEmpty ? "untitled" : slug)
    }

    /// Makes a draft from a job's plist, or a blank draft.
    ///
    /// - Parameter job: The job to edit, or `nil` for a blank draft.
    public init(job: LaunchJob?) {
        let plist = job?.plist ?? [:]
        let schedule = Schedule(plist: plist)

        name = plist[Self.nameKey]?.string ?? ""
        label = plist["Label"]?.string ?? ""

        // Show "<shell> -c <command>" jobs as a command; anything else as a program.
        if let command = job?.shellCommand {
            action = .command
            self.command = command
            program = ""
            arguments = []
        } else if let line = job?.commandLine, let first = line.first {
            action = .program
            command = ""
            program = first
            arguments = Array(line.dropFirst())
        } else {
            action = .command
            command = ""
            program = ""
            arguments = []
        }

        runAtLoad = schedule.runAtLoad

        repeats = schedule.interval != nil
        let seconds = schedule.interval ?? 3_600
        // Pick the largest unit that divides the interval evenly. `last(where:)`
        // works because the cases are declared smallest first.
        if let unit = IntervalUnit.allCases.last(where: { seconds % $0.rawValue == 0 }) {
            intervalUnit = unit
            intervalAmount = seconds / unit.rawValue
        } else {
            intervalUnit = .minutes
            intervalAmount = max(1, seconds / 60)
            originalIntervalSeconds = seconds
        }

        atTimes = !schedule.calendar.isEmpty
        calendarEntries = schedule.calendar.compactMap(CalendarEntry.init(rule:))
        customCalendar = schedule.calendar.filter { CalendarEntry(rule: $0) == nil }

        onPathChange = !schedule.watchPaths.isEmpty
        watchPaths = schedule.watchPaths

        keepAlive = schedule.keepAlive != .off
        originalKeepAlive = schedule.keepAlive == .conditional ? plist["KeepAlive"] : nil

        workingDirectory = plist["WorkingDirectory"]?.string ?? ""
        environment = (plist["EnvironmentVariables"]?.dictionary ?? [:])
            .compactMapValues(\.string)
            .sorted { $0.key < $1.key }
            .map { Variable(name: $0.key, value: $0.value) }
        standardOutPath = plist["StandardOutPath"]?.string ?? ""
        standardErrorPath = plist["StandardErrorPath"]?.string ?? ""
    }

    /// The command line the draft will run.
    public var commandLine: [String] {
        switch action {
        case .command: ["/bin/zsh", "-c", command]
        case .program: [program] + arguments
        }
    }

    /// Everything wrong with the draft, as sentences. Empty means it can be saved.
    ///
    /// - Parameter takenLabels: Labels other jobs already use.
    /// - Returns: The problems.
    public func problems(takenLabels: Set<String> = []) -> [String] {
        var problems: [String] = []
        let trimmedLabel = label.trimmingCharacters(in: .whitespaces)
        if trimmedLabel.isEmpty {
            problems.append("Enter a label.")
        } else if trimmedLabel.contains(where: { $0.isWhitespace || $0 == "/" }) {
            problems.append("The label can't contain spaces or slashes.")
        } else if takenLabels.contains(trimmedLabel) {
            problems.append("Another job already uses the label \(trimmedLabel).")
        }
        switch action {
        case .command where command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            problems.append("Enter a command to run.")
        case .program where program.isEmpty:
            problems.append("Choose a program to run.")
        case .program where !program.hasPrefix("/"):
            problems.append("The program needs a full path, starting with /.")
        default:
            break
        }
        if repeats && intervalAmount < 1 {
            problems.append("The repeat interval must be at least 1.")
        }
        if atTimes && calendarEntries.isEmpty && customCalendar.isEmpty {
            problems.append("Add at least one time, or turn off “At set times”.")
        }
        if atTimes && calendarEntries.contains(where: { $0.frequency == .weekly && $0.weekdays.isEmpty }) {
            problems.append("Pick at least one day for each weekly time.")
        }
        if onPathChange && watchPaths.filter({ !$0.isEmpty }).isEmpty {
            problems.append("Add a path to watch, or turn off “When a path changes”.")
        }
        if environment.contains(where: { $0.name.isEmpty || $0.name.contains("=") }) {
            problems.append("Each environment variable needs a name without “=”.")
        }
        return problems
    }

    /// Writes the draft's fields into a plist and returns the result.
    ///
    /// Keys the form doesn't cover stay as they were. A field left empty or
    /// switched off removes its key.
    ///
    /// - Parameter original: The plist to start from; empty for a new job.
    /// - Returns: The updated plist.
    public func apply(to original: [String: PlistValue]) -> [String: PlistValue] {
        // `var plist = original` copies the dictionary (value semantics), so
        // the caller's copy is never changed.
        var plist = original

        /// Sets a key, or removes it when the value is `nil`. Assigning `nil`
        /// through a dictionary subscript deletes the entry.
        func set(_ key: String, _ value: PlistValue?) {
            plist[key] = value
        }

        set("Label", .string(label.trimmingCharacters(in: .whitespaces)))
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        set(Self.nameKey, trimmedName.isEmpty ? nil : .string(trimmedName))

        // ProgramArguments alone is the clearest shape; drop `Program` so the two can't disagree.
        set("Program", nil)
        set("ProgramArguments", .array(commandLine.map(PlistValue.string)))

        set("RunAtLoad", runAtLoad ? .bool(true) : nil)

        let seconds = originalIntervalSeconds ?? intervalAmount * intervalUnit.rawValue
        set("StartInterval", repeats ? .integer(seconds) : nil)

        let rules = calendarEntries.map(\.rule) + customCalendar
        let dictionaries = rules.flatMap(Schedule.launchdDictionaries(for:))
        set("StartCalendarInterval", atTimes && !dictionaries.isEmpty
            ? .array(dictionaries.map(PlistValue.dictionary)) : nil)

        let paths = watchPaths.filter { !$0.isEmpty }
        set("WatchPaths", onPathChange && !paths.isEmpty ? .array(paths.map(PlistValue.string)) : nil)

        set("KeepAlive", keepAlive ? (originalKeepAlive ?? .bool(true)) : nil)

        set("WorkingDirectory", workingDirectory.isEmpty ? nil : .string(workingDirectory))
        // `Dictionary(_:uniquingKeysWith:)` builds a dictionary from pairs;
        // the closure decides which value wins if a name repeats.
        let variables = Dictionary(environment.map { ($0.name, PlistValue.string($0.value)) },
                                   uniquingKeysWith: { _, last in last })
        set("EnvironmentVariables", variables.isEmpty ? nil : .dictionary(variables))
        set("StandardOutPath", standardOutPath.isEmpty ? nil : .string(standardOutPath))
        set("StandardErrorPath", standardErrorPath.isEmpty ? nil : .string(standardErrorPath))
        return plist
    }
}

/// One editable time in the job editor: "Weekly on Mon and Fri at 9:00".
public struct CalendarEntry: Identifiable, Hashable, Sendable {
    /// How often the entry repeats.
    public enum Frequency: String, CaseIterable, Hashable, Sendable {
        /// Every hour at a minute.
        case hourly
        /// Every day at a time.
        case daily
        /// On some weekdays at a time.
        case weekly
        /// On one day of the month at a time.
        case monthly

        /// The name for pickers.
        public var title: String { rawValue.capitalized }
    }

    /// A stable ID for SwiftUI's `ForEach`.
    public var id = UUID()
    /// How often it repeats.
    public var frequency: Frequency
    /// Minute past the hour, 0–59.
    public var minute: Int
    /// Hour of the day, 0–23. Unused for `.hourly`.
    public var hour: Int
    /// Days of the week, 0–6 from Sunday. Used for `.weekly`.
    public var weekdays: Set<Int>
    /// Day of the month, 1–31. Used for `.monthly`.
    public var day: Int

    /// Makes an entry.
    ///
    /// - Parameters:
    ///   - frequency: How often it repeats.
    ///   - minute: Minute past the hour.
    ///   - hour: Hour of the day.
    ///   - weekdays: Days of the week, for `.weekly`.
    ///   - day: Day of the month, for `.monthly`.
    public init(frequency: Frequency, minute: Int = 0, hour: Int = 9, weekdays: Set<Int> = [1], day: Int = 1) {
        self.frequency = frequency
        self.minute = minute
        self.hour = hour
        self.weekdays = weekdays
        self.day = day
    }

    /// Reads a rule the form can show, or fails for any other shape.
    ///
    /// - Parameter rule: A calendar rule from a plist.
    public init?(rule: CalendarRule) {
        guard rule.months == nil, let minute = rule.minutes?.single else { return nil }
        switch (rule.hours?.single, rule.days, rule.weekdays) {
        case (nil, nil, nil) where rule.hours == nil:
            self.init(frequency: .hourly, minute: minute)
        case (let hour?, nil, nil):
            self.init(frequency: .daily, minute: minute, hour: hour)
        case (let hour?, nil, let weekdays?):
            self.init(frequency: .weekly, minute: minute, hour: hour, weekdays: weekdays)
        case (let hour?, let days?, nil) where days.count == 1:
            self.init(frequency: .monthly, minute: minute, hour: hour, day: days.single!)
        default:
            return nil
        }
    }

    /// The entry as a calendar rule.
    public var rule: CalendarRule {
        switch frequency {
        case .hourly: CalendarRule(minutes: [minute])
        case .daily: CalendarRule(minutes: [minute], hours: [hour])
        case .weekly: CalendarRule(minutes: [minute], hours: [hour], weekdays: weekdays)
        case .monthly: CalendarRule(minutes: [minute], hours: [hour], days: [day])
        }
    }

    /// The entry as five cron fields: `minute hour day month weekday`.
    public var cronExpression: String {
        switch frequency {
        case .hourly: "\(minute) * * * *"
        case .daily: "\(minute) \(hour) * * *"
        case .weekly: "\(minute) \(hour) * * \(weekdays.sorted().map(String.init).joined(separator: ","))"
        case .monthly: "\(minute) \(hour) \(day) * *"
        }
    }

    /// Reads a cron expression the form can show.
    ///
    /// - Parameter cronExpression: Five fields or a nickname such as `@daily`.
    public init?(cronExpression: String) {
        guard case .rule(let rule) = CronSchedule(expression: cronExpression) else { return nil }
        self.init(rule: rule)
    }

    /// Equality ignores the ID, so a draft that comes back to its starting
    /// values counts as unchanged.
    ///
    /// - Parameters:
    ///   - lhs: One entry.
    ///   - rhs: Another entry.
    /// - Returns: `true` if both describe the same times.
    public static func == (lhs: CalendarEntry, rhs: CalendarEntry) -> Bool {
        lhs.frequency == rhs.frequency && lhs.rule == rhs.rule
    }

    /// Hashes the same fields `==` compares.
    ///
    /// - Parameter hasher: The hasher to feed.
    public func hash(into hasher: inout Hasher) {
        hasher.combine(frequency)
        hasher.combine(rule)
    }
}
