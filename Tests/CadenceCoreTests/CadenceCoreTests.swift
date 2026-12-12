import Foundation
import Testing
// `@testable` also exposes `internal` declarations to the tests, not just `public` ones.
@testable import CadenceCore

// These tests use Swift Testing (`import Testing`). `@Suite` groups tests,
// `@Test` marks one, and `#expect` checks a condition and reports the actual
// values when it fails. `#require` also unwraps an Optional or stops the test.

/// A Gregorian calendar in Chicago, so the tests don't depend on this Mac's settings.
let chicago: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Chicago")!
    return calendar
}()

/// US English, for 12-hour times.
let english = Locale(identifier: "en_US")

/// Swaps the narrow no-break space Foundation puts before "AM"/"PM" for a plain one.
///
/// - Parameter text: Formatted text, or `nil`.
/// - Returns: The text with plain spaces.
func plain(_ text: String?) -> String? {
    text?.replacingOccurrences(of: "\u{202F}", with: " ")
}

/// Makes a date in Chicago.
///
/// - Parameters:
///   - year: Year.
///   - month: Month.
///   - day: Day.
///   - hour: Hour.
///   - minute: Minute.
/// - Returns: The date.
func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    chicago.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
}

/// Checks next-run search and English descriptions.
@Suite struct CalendarRuleTests {
    /// Saturday 12 December 2026, 10:30 in Chicago.
    let now = date(2026, 12, 12, 10, 30)

    /// A daily time later today fires today; an earlier one fires tomorrow.
    @Test func dailyNext() {
        #expect(CalendarRule(minutes: [0], hours: [11]).nextDate(after: now, in: chicago) == date(2026, 12, 12, 11))
        #expect(CalendarRule(minutes: [0], hours: [9]).nextDate(after: now, in: chicago) == date(2026, 12, 13, 9))
    }

    /// The search starts at the next whole minute, never the current one.
    @Test func strictlyAfter() {
        let rule = CalendarRule(minutes: [30], hours: [10])
        #expect(rule.nextDate(after: now, in: chicago) == date(2026, 12, 13, 10, 30))
    }

    /// Monday 9:00 from a Saturday is two days on.
    @Test func weekly() {
        #expect(CalendarRule(minutes: [0], hours: [9], weekdays: [1]).nextDate(after: now, in: chicago) == date(2026, 12, 14, 9))
    }

    /// A missing minute means every minute of that hour, as in launchd.
    @Test func missingMinuteIsEveryMinute() {
        let rule = CalendarRule(hours: [10])
        #expect(rule.nextDate(after: now, in: chicago) == date(2026, 12, 12, 10, 31))
    }

    /// With both day and weekday set, either one matching is enough (cron's rule).
    @Test func dayOrWeekday() {
        let rule = CalendarRule(minutes: [0], hours: [0], days: [20], weekdays: [1])
        #expect(rule.nextDate(after: now, in: chicago) == date(2026, 12, 14))
    }

    /// February 29th is found years ahead; February 31st never comes.
    @Test func rareAndImpossibleDays() {
        #expect(CalendarRule(minutes: [0], hours: [0], days: [29], months: [2]).nextDate(after: now, in: chicago) == date(2028, 2, 29))
        #expect(CalendarRule(minutes: [0], hours: [0], days: [31], months: [2]).nextDate(after: now, in: chicago) == nil)
    }

    /// A full set means "any", and weekday 7 means Sunday.
    @Test func normalization() {
        #expect(CalendarRule(minutes: Set(0...59)) == CalendarRule())
        #expect(CalendarRule(weekdays: [7]).weekdays == [0])
    }

    /// Common shapes read naturally.
    @Test(arguments: [
        (CalendarRule(minutes: [0], hours: [9]), "Every day at 9:00 AM"),
        (CalendarRule(minutes: [30], hours: [8], weekdays: Set(1...5)), "Weekdays at 8:30 AM"),
        (CalendarRule(minutes: [0], hours: [10], weekdays: [0, 6]), "Weekends at 10:00 AM"),
        (CalendarRule(minutes: [0], hours: [9], weekdays: [1, 3, 5]), "Mondays, Wednesdays and Fridays at 9:00 AM"),
        (CalendarRule(minutes: [0], hours: [0], days: [1]), "Monthly on the 1st at 12:00 AM"),
        (CalendarRule(minutes: [0], hours: [12], days: [25], months: [12]), "Yearly on December 25 at 12:00 PM"),
        (CalendarRule(minutes: [0], hours: [9, 17]), "Every day at 9:00 AM and 5:00 PM"),
        (CalendarRule(minutes: [0, 15, 30, 45]), "Every 15 minutes"),
        (CalendarRule(minutes: [5]), "Every hour at :05"),
        (CalendarRule(), "Every minute"),
        (CalendarRule(minutes: [0], hours: Set(stride(from: 0, to: 24, by: 2))), "Every 2 hours"),
        (CalendarRule(minutes: [0, 30], weekdays: Set(1...5)), "Every 30 minutes on weekdays"),
    ])
    func describe(rule: CalendarRule, text: String) {
        #expect(plain(rule.describe(locale: english)) == text)
    }

    /// Irregular rules give up rather than say something misleading.
    @Test func irregularIsNil() {
        #expect(CalendarRule(minutes: [1, 7], hours: [3, 9]).describe(locale: english) == nil)
    }
}

/// Checks reading launchd plists.
@Suite struct ScheduleTests {
    /// Parses an XML plist the way it sits on disk.
    ///
    /// - Parameter xml: The `<dict>` body.
    /// - Returns: The top-level dictionary.
    func plist(_ xml: String) throws -> [String: PlistValue] {
        let document = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>\(xml)</dict></plist>
        """
        return try PlistCoding.decode(Data(document.utf8))
    }

    /// Types survive decoding: booleans stay booleans, not 1 and 0.
    @Test func plistTypes() throws {
        let values = try plist("<key>A</key><true/><key>B</key><integer>1</integer><key>C</key><real>1.5</real>")
        #expect(values["A"] == .bool(true))
        #expect(values["B"] == .integer(1))
        #expect(values["C"] == .real(1.5))
    }

    /// Weekly dictionaries with one time merge into one rule and one phrase.
    @Test func mergesWeekdays() throws {
        let schedule = Schedule(plist: try plist("""
            <key>StartCalendarInterval</key><array>
              <dict><key>Weekday</key><integer>1</integer><key>Hour</key><integer>9</integer><key>Minute</key><integer>0</integer></dict>
              <dict><key>Weekday</key><integer>5</integer><key>Hour</key><integer>9</integer><key>Minute</key><integer>0</integer></dict>
            </array>
            <key>RunAtLoad</key><true/>
            """))
        #expect(schedule.calendar == [CalendarRule(minutes: [0], hours: [9], weekdays: [1, 5])])
        #expect(plain(schedule.summary(locale: english)) == "Mondays and Fridays at 9:00 AM · At login")
    }

    /// A single dictionary (not an array) is allowed too.
    @Test func singleDictionary() throws {
        let schedule = Schedule(plist: try plist(
            "<key>StartCalendarInterval</key><dict><key>Hour</key><integer>3</integer><key>Minute</key><integer>15</integer></dict>"))
        #expect(plain(schedule.summary(locale: english)) == "Every day at 3:15 AM")
    }

    /// Intervals use the largest whole unit.
    @Test(arguments: [(3600, "Every hour"), (900, "Every 15 minutes"), (172_800, "Every 2 days"), (90, "Every 90 seconds")])
    func interval(seconds: Int, text: String) {
        #expect(Schedule.intervalText(seconds) == text)
    }

    /// A plist with no trigger keys is on demand.
    @Test func onDemand() {
        let schedule = Schedule(plist: ["Label": .string("x")])
        #expect(schedule.isOnDemand)
        #expect(schedule.summary() == "On demand")
    }

    /// Expanding a rule gives one dictionary per combination.
    @Test func expandsForLaunchd() {
        let dictionaries = Schedule.launchdDictionaries(for: CalendarRule(minutes: [0], hours: [9], weekdays: [1, 3]))
        #expect(dictionaries == [
            ["Weekday": .integer(1), "Hour": .integer(9), "Minute": .integer(0)],
            ["Weekday": .integer(3), "Hour": .integer(9), "Minute": .integer(0)],
        ])
    }

    /// Program plus ProgramArguments: Program is the executable, the rest are arguments.
    @Test func commandLine() {
        let job = LaunchJob(url: URL(filePath: "/tmp/x.plist"), domain: .userAgent, plist: [
            "Program": .string("/usr/bin/real"),
            "ProgramArguments": .array([.string("argv0"), .string("--flag")]),
        ])
        #expect(job.commandLine == ["/usr/bin/real", "--flag"])
    }

    /// The owning app is found by walking up from the executable.
    @Test func enclosingApp() {
        let job = LaunchJob(url: URL(filePath: "/tmp/x.plist"), domain: .userAgent, plist: [
            "ProgramArguments": .array([.string("/Applications/Foo.app/Contents/MacOS/helper")]),
        ])
        #expect(job.enclosingApp?.path == "/Applications/Foo.app")
    }
}

/// Checks the editor's round trip.
@Suite struct JobDraftTests {
    /// Unknown keys survive an edit, and the form's keys are rewritten.
    @Test func keepsUnknownKeys() {
        let original: [String: PlistValue] = [
            "Label": .string("com.example.job"),
            "ProgramArguments": .array([.string("/bin/zsh"), .string("-c"), .string("echo hi")]),
            "StartInterval": .integer(3600),
            "LimitLoadToSessionType": .string("Aqua"),
            "SteamContentPaths": .array([.string("/x")]),
        ]
        var draft = JobDraft(job: LaunchJob(url: URL(filePath: "/tmp/j.plist"), domain: .userAgent, plist: original))
        #expect(draft.action == .command)
        #expect(draft.command == "echo hi")
        #expect(draft.repeats && draft.intervalAmount == 1 && draft.intervalUnit == .hours)

        draft.intervalAmount = 2
        let result = draft.apply(to: original)
        #expect(result["StartInterval"] == .integer(7200))
        #expect(result["LimitLoadToSessionType"] == .string("Aqua"))
        #expect(result["SteamContentPaths"] == original["SteamContentPaths"])
    }

    /// An unchanged draft writes back the same plist.
    @Test func unchangedRoundTrip() {
        let original: [String: PlistValue] = [
            "Label": .string("com.example.job"),
            "ProgramArguments": .array([.string("/usr/local/bin/tool"), .string("--go")]),
            "StartCalendarInterval": .array([
                .dictionary(["Weekday": .integer(1), "Hour": .integer(9), "Minute": .integer(0)]),
                .dictionary(["Weekday": .integer(3), "Hour": .integer(9), "Minute": .integer(0)]),
            ]),
            "KeepAlive": .dictionary(["SuccessfulExit": .bool(false)]),
            "StandardOutPath": .string("/tmp/out.log"),
        ]
        let draft = JobDraft(job: LaunchJob(url: URL(filePath: "/tmp/j.plist"), domain: .userAgent, plist: original))
        #expect(draft.calendarEntries.count == 1)
        #expect(draft.apply(to: original) == original)
    }

    /// Rules the form can't show are kept as custom rules.
    @Test func customRulesSurvive() {
        let original: [String: PlistValue] = [
            "Label": .string("x"),
            "ProgramArguments": .array([.string("/bin/echo")]),
            "StartCalendarInterval": .dictionary(["Month": .integer(6), "Day": .integer(1)]),
        ]
        let draft = JobDraft(job: LaunchJob(url: URL(filePath: "/tmp/j.plist"), domain: .userAgent, plist: original))
        #expect(draft.calendarEntries.isEmpty)
        #expect(draft.customCalendar.count == 1)
        #expect(draft.apply(to: original)["StartCalendarInterval"]
            == .array([.dictionary(["Month": .integer(6), "Day": .integer(1)])]))
    }

    /// Switching a trigger off removes its key.
    @Test func switchingOffRemovesKeys() {
        var draft = JobDraft.newJob(home: URL(filePath: "/Users/me"), path: "/usr/bin:/bin")
        draft.label = "local.cadence.test"
        draft.command = "true"
        #expect(draft.problems().isEmpty)
        #expect(draft.apply(to: [:])["StartCalendarInterval"] != nil)
        draft.atTimes = false
        #expect(draft.apply(to: [:])["StartCalendarInterval"] == nil)
    }

    /// The validator catches the common mistakes.
    @Test func problems() {
        var draft = JobDraft(job: nil)
        #expect(draft.problems().contains("Enter a label."))
        draft.label = "has space"
        #expect(draft.problems().contains("The label can't contain spaces or slashes."))
        draft.label = "taken"
        #expect(draft.problems(takenLabels: ["taken"]).contains("Another job already uses the label taken."))
        draft.action = .program
        draft.program = "relative/tool"
        #expect(draft.problems().contains("The program needs a full path, starting with /."))
    }

    /// Names become tidy labels.
    @Test func labelForName() {
        #expect(JobDraft.label(forName: "Back up Photos!") == "local.cadence.back-up-photos")
        #expect(JobDraft.label(forName: "  ") == "local.cadence.untitled")
    }
}

/// Checks `launchctl` output parsing.
@Suite struct LaunchctlTests {
    /// `launchctl list` rows: PID or `-`, status, label.
    @Test func list() {
        let text = "PID\tStatus\tLabel\n-\t0\tcom.a\n1098\t0\tcom.b\n-\t-9\tcom.c\n-\t1\tcom.d\n"
        let list = LaunchctlOutput.parseList(text)
        #expect(list["com.a"] == ServiceStatus(pid: nil, lastExitStatus: 0))
        #expect(list["com.b"]?.pid == 1098)
        #expect(JobState(status: list["com.c"], isDisabled: false) == .failed(status: -9))
        #expect(JobState(status: list["com.d"], isDisabled: false) == .failed(status: 1))
        #expect(JobState(status: list["com.b"], isDisabled: false) == .running(pid: 1098))
        #expect(JobState(status: nil, isDisabled: true) == .disabled)
        #expect(JobState(status: nil, isDisabled: false) == .notLoaded)
    }

    /// The services block of `launchctl print system`.
    @Test func domainServices() {
        let text = """
        system = {
        \tservices = {
        \t\t       0      - \tcom.apple.rpmuxd
        \t\t    3614      - \tcom.apple.lskdd
        \t\t       0      1 \tcom.example.broken
        \t\t       0   (pe) \tcom.apple.kernelmanager_helper
        \t}
        }
        """
        let services = LaunchctlOutput.parseDomainServices(text)
        #expect(services["com.apple.rpmuxd"] == ServiceStatus())
        #expect(services["com.apple.lskdd"]?.pid == 3614)
        #expect(services["com.example.broken"]?.lastExitStatus == 1)
        #expect(services["com.apple.kernelmanager_helper"] == ServiceStatus())
    }

    /// `print-disabled` in both the new and old wording.
    @Test func disabled() {
        let text = "\tdisabled services = {\n\t\t\"com.a\" => disabled\n\t\t\"com.b\" => enabled\n\t\t\"com.c\" => true\n\t}\n"
        #expect(LaunchctlOutput.parseDisabled(text) == ["com.a": true, "com.b": false, "com.c": true])
    }

    /// Only top-level keys count; nested blocks repeat `state`.
    @Test func detail() {
        let text = """
        gui/501/com.valvesoftware.steamclean = {
        \tactive count = 0
        \tstate = not running
        \truns = 3
        \tlast exit code = 0
        \tevent channels = {
        \t\tstate = active
        \t}
        }
        """
        let detail = LaunchctlOutput.parseDetail(text)
        #expect(detail.state == "not running")
        #expect(detail.runs == 3)
        #expect(detail.lastExitCode == "0")
    }

    /// Exit codes and signals read as words.
    @Test func describeExit() {
        #expect(LaunchctlOutput.describeExit(2) == "Exited with code 2")
        #expect(LaunchctlOutput.describeExit(-9) == "Killed by SIGKILL")
    }
}

/// Checks crontab parsing and writing.
@Suite struct CrontabTests {
    /// A crontab with every kind of line.
    let text = """
    # Backups
    MAILTO=""
    */15 * * * * /usr/local/bin/sync  --quiet
    0 9 * * mon-fri say "good   morning"

    @reboot /usr/bin/true
    #cadence-off# 30 2 * * * /bin/cleanup
    not a cron line

    """

    /// Unchanged text round-trips byte for byte.
    @Test func roundTrip() {
        #expect(Crontab(text: text).text == text)
    }

    /// Jobs, nicknames and switched-off jobs are found; commands keep their spacing.
    @Test func jobs() throws {
        let jobs = Crontab(text: text).jobs
        #expect(jobs.count == 4)
        #expect(jobs[0].command == "/usr/local/bin/sync  --quiet")
        #expect(jobs[1].command == "say \"good   morning\"")
        #expect(jobs[2].schedule == .reboot)
        #expect(jobs[3].isEnabled == false)
        #expect(jobs[0].schedule.describe(expression: jobs[0].expression, locale: english) == "Every 15 minutes")
        #expect(plain(jobs[1].schedule.describe(expression: jobs[1].expression, locale: english)) == "Weekdays at 9:00 AM")
    }

    /// Switching a job off adds the marker; nothing else changes.
    @Test func disable() throws {
        var crontab = Crontab(text: text)
        var job = try #require(crontab.jobs.first)
        job.isEnabled = false
        crontab.save(job)
        #expect(crontab.text.contains("#cadence-off# */15 * * * * /usr/local/bin/sync  --quiet\n"))
        #expect(crontab.text.contains("# Backups\nMAILTO=\"\"\n"))
    }

    /// New jobs go at the end; removed jobs disappear.
    @Test func addAndRemove() {
        var crontab = Crontab(text: "")
        crontab.save(CronJob(expression: "@daily", command: "echo hi"))
        #expect(crontab.text == "@daily echo hi\n")
        crontab.remove(id: crontab.jobs[0].id)
        #expect(crontab.text == "")
    }

    /// Fields: lists, ranges, steps, names, and errors.
    @Test func fields() {
        #expect(CronSchedule.parseField("1,5-7", range: 0...59, names: [:]) == [1, 5, 6, 7])
        #expect(CronSchedule.parseField("10-20/5", range: 0...59, names: [:]) == [10, 15, 20])
        #expect(CronSchedule.parseField("50/5", range: 0...59, names: [:]) == [50, 55])
        #expect(CronSchedule.parseField("jan,mar", range: 1...12, names: CronSchedule.monthNumbers) == [1, 3])
        #expect(CronSchedule.parseField("61", range: 0...59, names: [:]) == nil)
        #expect(CronSchedule.parseField("5-1", range: 0...59, names: [:]) == nil)
        #expect(CronSchedule(expression: "* * *") == .invalid)
    }

    /// Simple expressions round-trip through the editor's entry form.
    @Test(arguments: ["0 9 * * *", "15 * * * *", "30 8 * * 1,3,5", "0 0 1 * *"])
    func entryRoundTrip(expression: String) throws {
        let entry = try #require(CalendarEntry(cronExpression: expression))
        #expect(entry.cronExpression == expression)
    }

    /// Nicknames map to entries too; irregular expressions don't.
    @Test func entryFromNickname() {
        #expect(CalendarEntry(cronExpression: "@daily")?.cronExpression == "0 0 * * *")
        #expect(CalendarEntry(cronExpression: "*/5 * * * *") == nil)
    }

    /// Next run for a weekday rule from a Saturday.
    @Test func next() {
        let schedule = CronSchedule(expression: "0 9 * * 1-5")
        #expect(schedule.nextDate(after: date(2026, 12, 12, 10, 30), in: chicago) == date(2026, 12, 14, 9))
    }
}

/// Checks the login items parser against `sfltool dumpbtm` output.
@Suite struct BackgroundItemTests {
    /// Two users' sections; only uid 501's should be read.
    let dump = """
    ========================
     Records for UID 0 : FFFFEEEE-DDDD-CCCC-BBBB-AAAA00000000
    ========================

     Items:

     #1:
                     UUID: 0000
                     Name: RootThing
                     Type: daemon (0x10)
              Disposition: [enabled, allowed, notified] (0xb)
               Identifier: 16.root

    ========================
     Records for UID 501 : 7680F4F7-9280-4F64-9E9A-2C73B5E50212
    ========================

     Items:

     #1:
                     UUID: A1
                     Name: 1Password
           Developer Name: AgileBits Inc.
                     Type: app (0x2)
              Disposition: [disabled, allowed, not notified] (0x2)
               Identifier: 2.com.1password.1password
                      URL: /Applications/1Password.app

     #2:
                     UUID: A2
                     Name: 1Password Launcher
                     Type: login item (0x4)
              Disposition: [enabled, allowed, notified] (0xb)
               Identifier: 4.com.1password.1password-launcher
                      URL: Contents/Library/LoginItems/1Password Launcher.app
        Parent Identifier: 2.com.1password.1password

     #3:
                     UUID: A3
                     Name: Doppio
           Developer Name: (null)
                     Type: app (0x2)
              Disposition: [enabled, allowed, notified] (0xb)
               Identifier: 2.local.doppio.Doppio
                      URL: /Applications/Doppio.app

     #4:
                     UUID: A4
                     Name: steamclean
                     Type: legacy agent (0x10008)
              Disposition: [enabled, allowed, notified] (0xb)
               Identifier: 8.com.valvesoftware.steamclean
          Executable Path: /Users/501/Library/Application Support/Steam/SteamApps/steamclean
    """

    /// Fields, kinds and enabled state come through.
    @Test func parse() {
        let items = BackgroundItem.parse(dump: dump, uid: 501)
        #expect(items.map(\.name) == ["1Password", "1Password Launcher", "Doppio", "steamclean"])
        #expect(items[0].kind == .app && !items[0].isEnabled)
        #expect(items[1].kind == .loginItem && items[1].parentIdentifier == "2.com.1password.1password")
        #expect(items[2].developer == nil)
        #expect(items[3].kind == .agent)
        #expect(items[3].executablePath?.hasSuffix("steamclean") == true)
    }

    /// Enabled apps are "Open at Login"; helpers group under their app.
    @Test func arrange() {
        let login = LoginItems(items: BackgroundItem.parse(dump: dump, uid: 501))
        #expect(login.openAtLogin.map(\.name) == ["Doppio"])
        #expect(login.background.map(\.name) == ["1Password", "steamclean"])
        #expect(login.background[0].items.map(\.name) == ["1Password Launcher"])
    }
}

/// Checks script header parsing.
@Suite struct ScriptTests {
    /// Interpreters from plain and `env` shebangs.
    @Test(arguments: [
        ("#!/bin/bash\n", "bash"),
        ("#!/usr/bin/env python3\n", "python3"),
        ("#!/usr/bin/env -S deno run\n", "deno"),
        ("echo hi\n", nil),
    ])
    func interpreter(header: String, expected: String?) {
        #expect(Script.interpreter(fromHeader: header) == expected)
    }

    /// The first real comment is the description.
    @Test func summary() {
        #expect(Script.summary(fromHeader: "#!/bin/zsh\n# shellcheck disable=SC1\n\n# Backs up photos\necho") == "Backs up photos")
        #expect(Script.summary(fromHeader: "#!/bin/zsh\necho hi\n# later") == nil)
    }

    /// Output beyond the limit drops the oldest text.
    @Test func outputLimit() {
        var run = ScriptRun(scriptPath: "/x", started: .now)
        run.append(String(repeating: "a", count: ScriptRun.outputLimit))
        run.append("b")
        #expect(run.output.count == ScriptRun.outputLimit)
        #expect(run.output.hasSuffix("ab"))
    }
}

/// Checks the Up Next list.
@Suite struct UpcomingTests {
    /// Runs from both sources interleave by date, capped per job.
    @Test func list() {
        let job = LaunchJob(url: URL(filePath: "/tmp/a.plist"), domain: .userAgent, plist: [
            "Label": .string("a"),
            "StartCalendarInterval": .dictionary(["Hour": .integer(9), "Minute": .integer(0)]),
        ])
        let cron = CronJob(id: 3, expression: "3-59/10 * * * *", command: "tick")
        let off = CronJob(id: 4, expression: "* * * * *", command: "off", isEnabled: false)
        let runs = UpcomingRun.list(jobs: [job], cronJobs: [cron, off], now: date(2026, 12, 12, 8, 58),
                                    perJob: 2, calendar: chicago, locale: english)
        #expect(runs.map(\.title) == ["a", "tick", "tick", "a"])
        #expect(runs[0].date == date(2026, 12, 12, 9))
        #expect(runs[1].date == date(2026, 12, 12, 9, 3))
    }
}
