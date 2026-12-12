import Foundation

/// A set of wall-clock times, in the shape that both cron and launchd use.
///
/// Each field lists the values it allows; `nil` allows every value, like `*`
/// in a crontab or a missing key in a launchd `StartCalendarInterval`. One
/// rule serves both systems, so the next-run search and the English
/// descriptions are written once.
public struct CalendarRule: Hashable, Sendable {
    /// Minutes past the hour, 0–59.
    public var minutes: Set<Int>?
    /// Hours of the day, 0–23.
    public var hours: Set<Int>?
    /// Days of the month, 1–31.
    public var days: Set<Int>?
    /// Months, 1–12.
    public var months: Set<Int>?
    /// Days of the week, 0–6, where 0 is Sunday.
    public var weekdays: Set<Int>?

    /// Makes a rule. Every field defaults to "any value".
    ///
    /// A set that holds every value of its field becomes `nil`, so `*` and
    /// `0-59` describe the same rule and compare equal.
    ///
    /// - Parameters:
    ///   - minutes: Minutes past the hour, 0–59.
    ///   - hours: Hours, 0–23.
    ///   - days: Days of the month, 1–31.
    ///   - months: Months, 1–12.
    ///   - weekdays: Days of the week, 0–6 with 0 for Sunday. 7 also means Sunday.
    public init(
        minutes: Set<Int>? = nil,
        hours: Set<Int>? = nil,
        days: Set<Int>? = nil,
        months: Set<Int>? = nil,
        weekdays: Set<Int>? = nil
    ) {
        // `Optional.map` runs the closure only when the set is non-nil.
        self.minutes = minutes.map { Self.normalized($0, full: 0...59) } ?? nil
        self.hours = hours.map { Self.normalized($0, full: 0...23) } ?? nil
        self.days = days.map { Self.normalized($0, full: 1...31) } ?? nil
        self.months = months.map { Self.normalized($0, full: 1...12) } ?? nil
        let sundayFolded = weekdays.map { Set($0.map { $0 == 7 ? 0 : $0 }) }
        self.weekdays = sundayFolded.map { Self.normalized($0, full: 0...6) } ?? nil
    }

    /// Returns `nil` for a set that covers its whole field, else the set.
    ///
    /// - Parameters:
    ///   - set: The allowed values.
    ///   - full: Every value the field can hold.
    /// - Returns: `nil` for "any value", or the set unchanged.
    private static func normalized(_ set: Set<Int>, full: ClosedRange<Int>) -> Set<Int>? {
        full.allSatisfy(set.contains) ? nil : set
    }

    // MARK: - Next run

    /// The first matching minute strictly after `date`.
    ///
    /// The search walks forward one day at a time and checks each day's hours
    /// and minutes. It stops after nine years, which covers rare rules such
    /// as "February 29th"; a rule that never matches (like "February 31st")
    /// returns `nil`.
    ///
    /// When both `days` and `weekdays` are set, a day matches if *either*
    /// matches. That is cron's rule, and launchd copies it.
    ///
    /// - Parameters:
    ///   - date: The time to search after.
    ///   - calendar: The calendar and time zone the times are in.
    /// - Returns: The next matching time, or `nil` if none comes within nine years.
    public func nextDate(after date: Date, in calendar: Calendar = .current) -> Date? {
        // Jobs fire on whole minutes, so start at the next whole minute.
        guard let minuteStart = calendar.dateInterval(of: .minute, for: date)?.start,
              let earliest = calendar.date(byAdding: .minute, value: 1, to: minuteStart)
        else { return nil }

        let hourList = (hours ?? Set(0...23)).sorted()
        let minuteList = (minutes ?? Set(0...59)).sorted()
        var day = calendar.startOfDay(for: earliest)

        for _ in 0..<(366 * 9) {
            let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
            // `dateComponents` fills the fields we asked for, so the force
            // unwraps cannot fail. Foundation numbers weekdays 1–7 from
            // Sunday; cron and launchd use 0–6.
            if matchesDay(month: parts.month!, day: parts.day!, weekday: parts.weekday! - 1) {
                for hour in hourList {
                    for minute in minuteList {
                        var wanted = parts
                        wanted.hour = hour
                        wanted.minute = minute
                        wanted.weekday = nil
                        // On a daylight-saving jump, a missing time resolves
                        // to the next real one, which is what launchd does too.
                        if let candidate = calendar.date(from: wanted), candidate >= earliest {
                            return candidate
                        }
                    }
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return nil }
            day = next
        }
        return nil
    }

    /// Whether the rule allows a given calendar day.
    ///
    /// - Parameters:
    ///   - month: Month, 1–12.
    ///   - day: Day of the month, 1–31.
    ///   - weekday: Day of the week, 0–6 from Sunday.
    /// - Returns: `true` if jobs can run on that day.
    func matchesDay(month: Int, day: Int, weekday: Int) -> Bool {
        if let months, !months.contains(month) { return false }
        switch (days, weekdays) {
        case (nil, nil): return true
        case (let days?, nil): return days.contains(day)
        case (nil, let weekdays?): return weekdays.contains(weekday)
        case (let days?, let weekdays?): return days.contains(day) || weekdays.contains(weekday)
        }
    }

    // MARK: - English

    /// A short English description, such as "Weekdays at 9:00 AM" or "Every 15 minutes".
    ///
    /// - Parameter locale: The locale for times of day.
    /// - Returns: The description, or `nil` when the rule is too irregular to
    ///   say simply. Callers then show the raw expression.
    public func describe(locale: Locale = .current) -> String? {
        guard let dayPart = describeDays() else { return nil }

        // A single time of day: "Weekdays at 9:00 AM".
        if let hour = hours?.single, let minute = minutes?.single {
            let time = Self.timeText(hour: hour, minute: minute, locale: locale)
            return "\(dayPart.leading) at \(time)"
        }

        // A few times of day: "Every day at 9:00 AM and 5:00 PM".
        if let hours, hours.count <= 4, let minute = minutes?.single {
            let times = hours.sorted().map { Self.timeText(hour: $0, minute: minute, locale: locale) }
            return "\(dayPart.leading) at \(Self.list(times))"
        }

        // Repeats within the day: "Every 15 minutes on weekdays".
        let repeating: String
        switch (minutes, hours) {
        case (nil, nil):
            repeating = "Every minute"
        case (let minutes?, nil):
            if let step = Self.step(of: minutes, in: 60) {
                repeating = "Every \(step) minutes"
            } else if let minute = minutes.single {
                repeating = "Every hour at :\(Self.twoDigits(minute))"
            } else {
                return nil
            }
        case (let minutes?, let hours?):
            guard minutes == [0], let step = Self.step(of: hours, in: 24) else { return nil }
            repeating = "Every \(step) hours"
        case (nil, _?):
            return nil
        }
        return dayPart.trailing.isEmpty ? repeating : "\(repeating) \(dayPart.trailing)"
    }

    /// The days part of a description, in two word orders.
    struct DayText {
        /// Opens a sentence: "Every day", "Weekdays", "Mondays".
        var leading: String
        /// Follows a phrase: "", "on weekdays", "on Mondays".
        var trailing: String
    }

    /// Describes the days the rule runs on.
    ///
    /// - Returns: The text, or `nil` if the combination is irregular.
    func describeDays() -> DayText? {
        switch (days, weekdays, months) {
        case (nil, nil, nil):
            return DayText(leading: "Every day", trailing: "")
        case (nil, let weekdays?, nil):
            let text: String
            if weekdays == Set(1...5) {
                text = "weekdays"
            } else if weekdays == [0, 6] {
                text = "weekends"
            } else {
                text = Self.list(Self.orderedWeekdays(weekdays).map { Self.weekdayNames[$0] + "s" })
            }
            return DayText(leading: text.prefix(1).uppercased() + text.dropFirst(), trailing: "on \(text)")
        case (let days?, nil, nil):
            let text = "the " + Self.list(days.sorted().map(Self.ordinal))
            return DayText(leading: "Monthly on \(text)", trailing: "on \(text) of the month")
        case (let days?, nil, let months?) where days.count == 1 && months.count == 1:
            let text = "\(Self.monthNames[months.single! - 1]) \(days.single!)"
            return DayText(leading: "Yearly on \(text)", trailing: "on \(text)")
        case (nil, nil, let months?):
            let text = "in " + Self.list(months.sorted().map { Self.monthNames[$0 - 1] })
            return DayText(leading: "Every day \(text)", trailing: text)
        default:
            return nil
        }
    }

    /// English weekday names, indexed 0–6 from Sunday.
    public static let weekdayNames = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
    /// Three-letter weekday names, indexed 0–6 from Sunday.
    public static let shortWeekdayNames = weekdayNames.map { String($0.prefix(3)) }
    /// English month names, indexed 0–11.
    public static let monthNames = ["January", "February", "March", "April", "May", "June", "July",
                                    "August", "September", "October", "November", "December"]

    /// Weekdays in the order people list them: Monday first, Sunday last.
    ///
    /// - Parameter weekdays: Days 0–6 from Sunday.
    /// - Returns: The days, sorted Monday to Sunday.
    public static func orderedWeekdays(_ weekdays: Set<Int>) -> [Int] {
        // `(day + 6) % 7` maps Monday → 0 … Sunday → 6 just for sorting.
        weekdays.sorted { ($0 + 6) % 7 < ($1 + 6) % 7 }
    }

    /// Formats a time of day in the locale's style, such as "9:00 AM" or "09:00".
    ///
    /// - Parameters:
    ///   - hour: Hour, 0–23.
    ///   - minute: Minute, 0–59.
    ///   - locale: The locale to format for.
    /// - Returns: The time as text.
    public static func timeText(hour: Int, minute: Int, locale: Locale) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute))!
        var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar)
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    /// "1st", "2nd", "3rd", "4th", …
    ///
    /// - Parameter number: A day of the month.
    /// - Returns: The English ordinal.
    static func ordinal(_ number: Int) -> String {
        let suffix: String
        switch (number % 10, number % 100) {
        case (_, 11...13): suffix = "th"
        case (1, _): suffix = "st"
        case (2, _): suffix = "nd"
        case (3, _): suffix = "rd"
        default: suffix = "th"
        }
        return "\(number)\(suffix)"
    }

    /// Pads a number to two digits: 5 → "05".
    ///
    /// - Parameter number: A number from 0 to 99.
    /// - Returns: The padded text.
    static func twoDigits(_ number: Int) -> String {
        number < 10 ? "0\(number)" : "\(number)"
    }

    /// Joins words the English way: "a", "a and b", "a, b and c".
    ///
    /// - Parameter items: The words.
    /// - Returns: The joined text.
    static func list(_ items: [String]) -> String {
        guard items.count > 1 else { return items.first ?? "" }
        return items.dropLast().joined(separator: ", ") + " and " + items.last!
    }

    /// The step of an evenly spaced set that starts at 0, such as {0, 15, 30, 45} → 15.
    ///
    /// - Parameters:
    ///   - set: The values.
    ///   - period: The field's size: 60 for minutes, 24 for hours.
    /// - Returns: The step, or `nil` if the set isn't evenly spaced from 0 or
    ///   doesn't divide the period evenly.
    static func step(of set: Set<Int>, in period: Int) -> Int? {
        let sorted = set.sorted()
        guard sorted.count > 1, sorted[0] == 0 else { return nil }
        let step = sorted[1]
        guard period % step == 0, sorted == Array(stride(from: 0, to: period, by: step)) else { return nil }
        return step
    }
}

extension Set {
    /// The only element, if the set has exactly one.
    public var single: Element? {
        count == 1 ? first : nil
    }
}
