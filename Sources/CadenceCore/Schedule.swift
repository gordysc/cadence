import Foundation

/// When launchd starts a job, read from the plist's trigger keys.
public struct Schedule: Hashable, Sendable {
    /// How `KeepAlive` is set.
    public enum KeepAlive: Hashable, Sendable {
        /// Not set, or `false`.
        case off
        /// `true`: launchd restarts the job whenever it exits.
        case always
        /// A dictionary of conditions, such as "while a path exists".
        case conditional
    }

    /// `StartCalendarInterval`, merged into as few rules as possible.
    public var calendar: [CalendarRule]
    /// `StartInterval`, in seconds.
    public var interval: Int?
    /// `RunAtLoad`: start when the job loads, which for agents is at login.
    public var runAtLoad: Bool
    /// `KeepAlive`.
    public var keepAlive: KeepAlive
    /// `WatchPaths`: start when one of these paths changes.
    public var watchPaths: [String]
    /// `QueueDirectories`: start while one of these folders is not empty.
    public var queueDirectories: [String]
    /// `StartOnMount`: start when a disk mounts.
    public var startOnMount: Bool

    /// Reads the trigger keys from a plist.
    ///
    /// - Parameter plist: A job's top-level dictionary.
    public init(plist: [String: PlistValue]) {
        // `StartCalendarInterval` may be one dictionary or an array of them.
        let dictionaries: [[String: PlistValue]]
        switch plist["StartCalendarInterval"] {
        case .dictionary(let one)?: dictionaries = [one]
        case .array(let many)?: dictionaries = many.compactMap(\.dictionary)
        default: dictionaries = []
        }
        calendar = Self.merged(dictionaries.map(Self.rule(fromLaunchd:)))
        interval = plist["StartInterval"]?.integer
        runAtLoad = plist["RunAtLoad"]?.bool ?? false
        switch plist["KeepAlive"] {
        case .bool(true)?: keepAlive = .always
        case .dictionary?: keepAlive = .conditional
        default: keepAlive = .off
        }
        watchPaths = plist["WatchPaths"]?.strings ?? []
        queueDirectories = plist["QueueDirectories"]?.strings ?? []
        startOnMount = plist["StartOnMount"]?.bool ?? false
    }

    /// Makes a rule from one `StartCalendarInterval` dictionary.
    ///
    /// - Parameter dictionary: Keys `Minute`, `Hour`, `Day`, `Weekday`, `Month`.
    /// - Returns: The rule; a missing key means "any value".
    public static func rule(fromLaunchd dictionary: [String: PlistValue]) -> CalendarRule {
        /// Reads one key as a one-element set.
        func value(_ key: String) -> Set<Int>? {
            dictionary[key]?.integer.map { [$0] }
        }
        return CalendarRule(
            minutes: value("Minute"),
            hours: value("Hour"),
            days: value("Day"),
            months: value("Month"),
            weekdays: value("Weekday")
        )
    }

    /// Expands a rule into the `StartCalendarInterval` dictionaries launchd needs.
    ///
    /// launchd allows one value per key, so a rule with several values in a
    /// field becomes one dictionary per combination.
    ///
    /// - Parameter rule: The rule to expand.
    /// - Returns: One dictionary per combination of values.
    public static func launchdDictionaries(for rule: CalendarRule) -> [[String: PlistValue]] {
        var result: [[String: PlistValue]] = [[:]]
        let fields: [(String, Set<Int>?)] = [
            ("Month", rule.months), ("Day", rule.days), ("Weekday", rule.weekdays),
            ("Hour", rule.hours), ("Minute", rule.minutes),
        ]
        for (key, values) in fields {
            // `guard let` skips "any value" fields: launchd reads a missing key as a wildcard.
            guard let values else { continue }
            result = result.flatMap { partial in
                values.sorted().map { value in
                    var next = partial
                    next[key] = .integer(value)
                    return next
                }
            }
        }
        return result
    }

    /// Merges rules that differ in only one field, such as "Monday 9:00" and
    /// "Friday 9:00" into "Monday and Friday 9:00".
    ///
    /// The union is exact: a time matches the merged rule only if it matched
    /// one of the originals.
    ///
    /// - Parameter rules: Rules in plist order.
    /// - Returns: The merged rules, still in first-seen order.
    public static func merged(_ rules: [CalendarRule]) -> [CalendarRule] {
        var result: [CalendarRule] = []
        for rule in rules {
            if let index = result.firstIndex(where: { mergeable($0, rule) != nil }) {
                result[index] = mergeable(result[index], rule)!
            } else if !result.contains(rule) {
                result.append(rule)
            }
        }
        return result
    }

    /// The union of two rules, if they differ in exactly one field and both set that field.
    ///
    /// - Parameters:
    ///   - a: One rule.
    ///   - b: Another rule.
    /// - Returns: The merged rule, or `nil` if a single rule can't express the union.
    static func mergeable(_ a: CalendarRule, _ b: CalendarRule) -> CalendarRule? {
        // Key paths (`\.minutes`) name a property without reading it, so one
        // loop can handle all five fields.
        let fields: [WritableKeyPath<CalendarRule, Set<Int>?>] = [\.minutes, \.hours, \.days, \.months, \.weekdays]
        let different = fields.filter { a[keyPath: $0] != b[keyPath: $0] }
        guard different.count == 1,
              let left = a[keyPath: different[0]],
              let right = b[keyPath: different[0]]
        else { return nil }
        var union = a
        union[keyPath: different[0]] = left.union(right)
        // Re-run the initializer so a now-full set collapses to "any value".
        return CalendarRule(minutes: union.minutes, hours: union.hours, days: union.days,
                            months: union.months, weekdays: union.weekdays)
    }

    /// Whether any trigger is set. A job with none only runs when something asks for it.
    public var isOnDemand: Bool {
        calendar.isEmpty && interval == nil && !runAtLoad && keepAlive == .off
            && watchPaths.isEmpty && queueDirectories.isEmpty && !startOnMount
    }

    /// The next time a calendar rule fires, or `nil` if the job has no calendar.
    ///
    /// `StartInterval` timers aren't included: launchd doesn't publish when the
    /// last one fired, so the next one can't be known.
    ///
    /// - Parameters:
    ///   - date: The time to search after.
    ///   - calendar: The calendar and time zone.
    /// - Returns: The earliest next time across all rules.
    public func nextDate(after date: Date, in calendar: Calendar = .current) -> Date? {
        self.calendar.compactMap { $0.nextDate(after: date, in: calendar) }.min()
    }

    /// One line for lists, such as "Weekdays at 9:00 AM · At login".
    ///
    /// - Parameters:
    ///   - isDaemon: Daemons load at startup rather than at login.
    ///   - locale: The locale for times.
    /// - Returns: The summary.
    public func summary(isDaemon: Bool = false, locale: Locale = .current) -> String {
        var parts: [String] = []
        switch keepAlive {
        case .always: parts.append("Always running")
        case .conditional: parts.append("Kept alive on conditions")
        case .off: break
        }
        if let interval { parts.append(Self.intervalText(interval)) }
        for rule in calendar {
            parts.append(rule.describe(locale: locale) ?? "On a custom calendar")
        }
        if !watchPaths.isEmpty { parts.append("When a watched path changes") }
        if !queueDirectories.isEmpty { parts.append("When files arrive") }
        if startOnMount { parts.append("When a disk mounts") }
        if runAtLoad { parts.append(isDaemon ? "At startup" : "At login") }
        return parts.isEmpty ? "On demand" : parts.joined(separator: " · ")
    }

    /// "Every 15 minutes", "Every hour", "Every 2 days", "Every 90 seconds".
    ///
    /// - Parameter seconds: The interval.
    /// - Returns: The interval in the largest whole unit.
    public static func intervalText(_ seconds: Int) -> String {
        /// Builds "Every unit" or "Every N units".
        func every(_ amount: Int, _ unit: String) -> String {
            amount == 1 ? "Every \(unit)" : "Every \(amount) \(unit)s"
        }
        if seconds > 0, seconds % 86_400 == 0 { return every(seconds / 86_400, "day") }
        if seconds > 0, seconds % 3_600 == 0 { return every(seconds / 3_600, "hour") }
        if seconds > 0, seconds % 60 == 0 { return every(seconds / 60, "minute") }
        return every(seconds, "second")
    }
}
