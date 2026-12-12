import Foundation

/// A user's crontab, line by line.
///
/// Comments, blank lines and variables such as `MAILTO=` are kept verbatim,
/// so writing the crontab back changes only the jobs that were edited.
public struct Crontab: Equatable, Sendable {
    /// One line of the file.
    public enum Line: Equatable, Sendable {
        /// A job, enabled or switched off by Cadence.
        case job(CronJob)
        /// Anything else, kept exactly as written.
        case other(String)
    }

    /// The prefix Cadence puts in front of a job to switch it off. cron sees a comment.
    public static let disabledMarker = "#cadence-off# "

    /// The file's lines, in order.
    public var lines: [Line]

    /// Parses crontab text, as `crontab -l` prints it.
    ///
    /// - Parameter text: The crontab. Empty for none.
    public init(text: String) {
        // `omittingEmptySubsequences: false` keeps blank lines, which matter for round trips.
        var rawLines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if rawLines.last == "" { rawLines.removeLast() }
        lines = rawLines.enumerated().map { index, raw in
            // `if let` + `else` turns "parsed a job?" into one of the two cases.
            if let job = CronJob(line: raw, id: index) { .job(job) } else { .other(raw) }
        }
    }

    /// The text to hand to `crontab -`. cron needs the final newline.
    public var text: String {
        let body = lines.map { line in
            switch line {
            case .job(let job): job.line
            case .other(let raw): raw
            }
        }
        return body.isEmpty ? "" : body.joined(separator: "\n") + "\n"
    }

    /// The jobs, in file order.
    public var jobs: [CronJob] {
        lines.compactMap { line in
            if case .job(let job) = line { job } else { nil }
        }
    }

    /// Replaces the job with the same ID, or appends a new job.
    ///
    /// `mutating` is required because `Crontab` is a struct: a method that
    /// changes `self` must say so, and callers need a `var`.
    ///
    /// - Parameter job: The job to save.
    public mutating func save(_ job: CronJob) {
        if let index = lines.firstIndex(where: { if case .job(let old) = $0 { old.id == job.id } else { false } }) {
            lines[index] = .job(job)
        } else {
            var added = job
            added.id = lines.count
            lines.append(.job(added))
        }
    }

    /// Removes the job with an ID.
    ///
    /// - Parameter id: The job's ID.
    public mutating func remove(id: Int) {
        lines.removeAll { if case .job(let job) = $0 { job.id == id } else { false } }
    }
}

/// One crontab entry: when, and what to run.
public struct CronJob: Identifiable, Hashable, Sendable {
    /// The line number in the crontab. Stable across reloads of the same text.
    public var id: Int
    /// The five time fields, or a nickname such as `@daily` or `@reboot`.
    public var expression: String
    /// The shell command, everything after the time fields.
    public var command: String
    /// `false` when Cadence has switched the job off.
    public var isEnabled: Bool

    /// Makes a job.
    ///
    /// - Parameters:
    ///   - id: The line number; ``Crontab/save(_:)`` assigns one to new jobs.
    ///   - expression: The time fields.
    ///   - command: The command.
    ///   - isEnabled: Whether cron runs it.
    public init(id: Int = -1, expression: String, command: String, isEnabled: Bool = true) {
        self.id = id
        self.expression = expression
        self.command = command
        self.isEnabled = isEnabled
    }

    /// Parses one crontab line, or fails if it isn't a job.
    ///
    /// - Parameters:
    ///   - line: The raw line.
    ///   - id: Its line number.
    public init?(line: String, id: Int) {
        var body = line.trimmingCharacters(in: .whitespaces)
        var enabled = true
        if body.hasPrefix(Crontab.disabledMarker) {
            body.removeFirst(Crontab.disabledMarker.count)
            enabled = false
        }
        guard !body.isEmpty, !body.hasPrefix("#") else { return nil }

        // A nickname takes one field; the classic form takes five.
        let fieldCount = body.hasPrefix("@") ? 1 : 5
        guard let (fields, command) = Self.split(body, fieldCount: fieldCount),
              !command.isEmpty,
              CronSchedule(expression: fields) != .invalid
        else { return nil }

        self.init(id: id, expression: fields, command: command, isEnabled: enabled)
    }

    /// Splits a line into its first `fieldCount` whitespace-separated fields and the rest.
    ///
    /// The rest is returned untouched, so a command's own spacing survives.
    ///
    /// - Parameters:
    ///   - body: The line.
    ///   - fieldCount: How many fields come first.
    /// - Returns: The fields joined by single spaces, and the remainder; or
    ///   `nil` if the line has too few fields.
    static func split(_ body: String, fieldCount: Int) -> (String, String)? {
        var fields: [Substring] = []
        var rest = Substring(body)
        while fields.count < fieldCount {
            rest = rest.drop(while: \.isWhitespace)
            // `firstIndex(where:)` finds the end of this field, or `nil` at the end of the line.
            let end = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
            guard end > rest.startIndex else { return nil }
            fields.append(rest[..<end])
            rest = rest[end...]
        }
        return (fields.joined(separator: " "), rest.trimmingCharacters(in: .whitespaces))
    }

    /// The line as it goes into the crontab.
    public var line: String {
        (isEnabled ? "" : Crontab.disabledMarker) + expression + " " + command
    }

    /// When cron runs the job.
    public var schedule: CronSchedule {
        CronSchedule(expression: expression)
    }
}

/// A parsed cron time expression.
public enum CronSchedule: Hashable, Sendable {
    /// Runs at matching times.
    case rule(CalendarRule)
    /// `@reboot`: runs once when cron starts.
    case reboot
    /// The expression doesn't parse.
    case invalid

    /// The standard nicknames and the five fields each stands for.
    static let nicknames = [
        "@yearly": "0 0 1 1 *", "@annually": "0 0 1 1 *", "@monthly": "0 0 1 * *",
        "@weekly": "0 0 * * 0", "@daily": "0 0 * * *", "@midnight": "0 0 * * *", "@hourly": "0 * * * *",
    ]

    /// Parses five fields (`minute hour day month weekday`) or a nickname.
    ///
    /// - Parameter expression: The expression.
    public init(expression: String) {
        let trimmed = expression.trimmingCharacters(in: .whitespaces).lowercased()
        if trimmed == "@reboot" {
            self = .reboot
            return
        }
        let fields = (Self.nicknames[trimmed] ?? trimmed).split(separator: " ").map(String.init)
        guard fields.count == 5,
              let minutes = Self.parseField(fields[0], range: 0...59, names: [:]),
              let hours = Self.parseField(fields[1], range: 0...23, names: [:]),
              let days = Self.parseField(fields[2], range: 1...31, names: [:]),
              let months = Self.parseField(fields[3], range: 1...12, names: Self.monthNumbers),
              let weekdays = Self.parseField(fields[4], range: 0...7, names: Self.weekdayNumbers)
        else {
            self = .invalid
            return
        }
        // A field that starts with `*` is "unrestricted" for cron's day rule,
        // even with a step. `CalendarRule` treats full sets as unrestricted, so
        // `*/1` and `*` agree; a stepped `*/2` stays restricted, as in cron.
        self = .rule(CalendarRule(minutes: minutes, hours: hours, days: days, months: months, weekdays: weekdays))
    }

    /// Month abbreviations cron accepts.
    static let monthNumbers: [String: Int] = [
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
        "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
    ]
    /// Weekday abbreviations cron accepts.
    static let weekdayNumbers: [String: Int] = ["sun": 0, "mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6]

    /// Parses one field: `*`, `5`, `1-5`, `*/15`, `1-30/2`, `mon-fri`, or a comma list of these.
    ///
    /// - Parameters:
    ///   - field: The field's text.
    ///   - range: The values the field allows.
    ///   - names: Names that stand for numbers, such as `jan`.
    /// - Returns: The allowed values, or `nil` if the field is malformed.
    static func parseField(_ field: String, range: ClosedRange<Int>, names: [String: Int]) -> Set<Int>? {
        /// Reads a number or a name.
        func number(_ text: Substring) -> Int? {
            Int(text) ?? names[String(text)]
        }

        var values: Set<Int> = []
        for item in field.split(separator: ",", omittingEmptySubsequences: false) {
            let stepParts = item.split(separator: "/", omittingEmptySubsequences: false)
            guard stepParts.count <= 2 else { return nil }
            var step = 1
            if stepParts.count == 2 {
                guard let parsed = Int(stepParts[1]), parsed > 0 else { return nil }
                step = parsed
            }

            let base = stepParts[0]
            let low: Int
            let high: Int
            if base == "*" {
                (low, high) = (range.lowerBound, range.upperBound)
            } else if let dash = base.firstIndex(of: "-") {
                guard let start = number(base[..<dash]),
                      let end = number(base[base.index(after: dash)...]),
                      start <= end
                else { return nil }
                (low, high) = (start, end)
            } else {
                guard let single = number(base) else { return nil }
                // `5/10` means "from 5 to the end, every 10".
                (low, high) = (single, stepParts.count == 2 ? range.upperBound : single)
            }
            guard range.contains(low), range.contains(high) else { return nil }
            values.formUnion(stride(from: low, through: high, by: step))
        }
        return values
    }

    /// The next run after a time, for timed rules.
    ///
    /// - Parameters:
    ///   - date: The time to search after.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The next run, or `nil` for `@reboot` and invalid expressions.
    public func nextDate(after date: Date, in calendar: Calendar = .current) -> Date? {
        if case .rule(let rule) = self { rule.nextDate(after: date, in: calendar) } else { nil }
    }

    /// An English description, falling back to the expression itself.
    ///
    /// - Parameters:
    ///   - expression: The original expression, for the fallback.
    ///   - locale: The locale for times.
    /// - Returns: Text such as "Every 15 minutes" or "At startup".
    public func describe(expression: String, locale: Locale = .current) -> String {
        switch self {
        case .rule(let rule): rule.describe(locale: locale) ?? expression
        case .reboot: "At startup"
        case .invalid: "Invalid schedule"
        }
    }
}
