import Foundation

/// A future run of a launchd or cron job, for the Up Next timeline.
public struct UpcomingRun: Identifiable, Hashable, Sendable {
    /// Which job runs.
    public enum Source: Hashable, Sendable {
        /// A launchd job, by ``LaunchJob/id``.
        case launchd(String)
        /// A cron job, by ``CronJob/id``.
        case cron(Int)
    }

    /// When it runs.
    public var date: Date
    /// The job.
    public var source: Source
    /// The job's name.
    public var title: String
    /// The job's schedule, in words.
    public var schedule: String

    /// Unique per job and time.
    public var id: String { "\(source)@\(date.timeIntervalSinceReferenceDate)" }

    /// Lists the coming runs of every timed job, soonest first.
    ///
    /// Jobs that fire every few minutes would drown the list, so each job
    /// contributes at most `perJob` runs.
    ///
    /// - Parameters:
    ///   - jobs: launchd jobs.
    ///   - cronJobs: cron jobs. Switched-off ones are skipped.
    ///   - now: The start of the window.
    ///   - window: How far ahead to look, in seconds.
    ///   - perJob: The most runs per job.
    ///   - calendar: The calendar and time zone.
    ///   - locale: The locale for schedule text.
    /// - Returns: The runs, sorted by date.
    public static func list(
        jobs: [LaunchJob],
        cronJobs: [CronJob],
        now: Date,
        window: TimeInterval = 7 * 86_400,
        perJob: Int = 4,
        calendar: Calendar = .current,
        locale: Locale = .current
    ) -> [UpcomingRun] {
        let end = now.addingTimeInterval(window)

        /// Steps a "next date" function forward up to `perJob` times inside the window.
        func dates(_ next: (Date) -> Date?) -> [Date] {
            var result: [Date] = []
            var cursor = now
            while result.count < perJob, let date = next(cursor), date <= end {
                result.append(date)
                cursor = date
            }
            return result
        }

        var runs: [UpcomingRun] = []
        for job in jobs where !job.schedule.calendar.isEmpty {
            let schedule = job.schedule
            let text = schedule.summary(isDaemon: job.domain.isDaemon, locale: locale)
            for date in dates({ schedule.nextDate(after: $0, in: calendar) }) {
                runs.append(UpcomingRun(date: date, source: .launchd(job.id), title: job.displayName, schedule: text))
            }
        }
        for job in cronJobs where job.isEnabled {
            let schedule = job.schedule
            let text = schedule.describe(expression: job.expression, locale: locale)
            for date in dates({ schedule.nextDate(after: $0, in: calendar) }) {
                runs.append(UpcomingRun(date: date, source: .cron(job.id), title: job.command, schedule: text))
            }
        }
        return runs.sorted { $0.date < $1.date }
    }
}
