import AppKit
import CadenceCore
import Foundation
import Observation

/// A sidebar destination.
enum SidebarSection: String, Hashable, CaseIterable {
    /// Every timed run in the next week.
    case upNext
    /// Jobs whose last run failed.
    case attention
    /// `~/Library/LaunchAgents`.
    case agents
    /// Your crontab.
    case cron
    /// The script library.
    case scripts
    /// System Settings' login items.
    case loginItems
    /// Third-party agents and daemons in `/Library`.
    case global
    /// macOS's own agents and daemons.
    case apple

    /// The sidebar title.
    var title: String {
        switch self {
        case .upNext: "Up Next"
        case .attention: "Needs Attention"
        case .agents: "Launch Agents"
        case .cron: "Cron Jobs"
        case .scripts: "Scripts"
        case .loginItems: "Login Items"
        case .global: "Installed by Apps"
        case .apple: "macOS Services"
        }
    }

    /// The sidebar's SF Symbol.
    var symbol: String {
        switch self {
        case .upNext: "calendar.day.timeline.left"
        case .attention: "exclamationmark.triangle"
        case .agents: "person.crop.circle.badge.clock"
        case .cron: "clock.arrow.2.circlepath"
        case .scripts: "scroll"
        case .loginItems: "power"
        case .global: "shippingbox"
        case .apple: "apple.logo"
        }
    }
}

/// What the detail column shows.
enum Selection: Hashable {
    /// A launchd job, by ``LaunchJob/id``.
    case job(String)
    /// A cron job, by ``CronJob/id``.
    case cron(Int)
    /// A script, by path.
    case script(String)
    /// A login item, by its record UUID.
    case loginItem(String)
}

/// A sheet the main window shows.
///
/// `Identifiable` lets SwiftUI's `.sheet(item:)` present it while it is
/// non-nil and dismiss it when it goes back to `nil`.
enum Editor: Identifiable {
    /// The launchd job editor. `original` is `nil` for a new job.
    case job(draft: JobDraft, original: LaunchJob?)
    /// The cron job editor.
    case cron(CronJob)
    /// The new-script sheet.
    case newScript

    /// A fresh ID each time, so reopening the editor resets its state.
    var id: String {
        switch self {
        case .job(_, let original): "job-\(original?.id ?? "new")"
        case .cron(let job): "cron-\(job.id)"
        case .newScript: "new-script"
        }
    }
}

/// The app's state and every action that changes it.
///
/// `@Observable` makes SwiftUI track which properties each view reads and
/// re-render only those views when they change. `@MainActor` keeps all of it
/// on the main thread, which SwiftUI requires.
@MainActor
@Observable
final class AppModel {
    // MARK: Navigation

    /// The sidebar selection.
    var section: SidebarSection = .agents
    /// The detail column's selection.
    var selection: Selection?
    /// The open sheet, if any.
    var editor: Editor?
    /// The text in the search field.
    var searchText = ""
    /// An error to show in an alert.
    var errorMessage: String?

    // MARK: launchd

    /// Jobs in `~/Library/LaunchAgents`.
    private(set) var userJobs: [LaunchJob] = []
    /// Jobs in `/Library/LaunchAgents` and `/Library/LaunchDaemons`.
    private(set) var globalJobs: [LaunchJob] = []
    /// Jobs in `/System/Library`, loaded the first time they're shown.
    private(set) var appleJobs: [LaunchJob] = []
    /// Plists that failed to parse, with the reason.
    private(set) var brokenPlists: [URL: String] = [:]
    /// Status of jobs loaded in your session.
    private(set) var userStatus: [String: ServiceStatus] = [:]
    /// Status of system daemons.
    private(set) var systemStatus: [String: ServiceStatus] = [:]
    /// Disabled overrides for your session.
    private(set) var userDisabled: [String: Bool] = [:]
    /// Disabled overrides for the system domain.
    private(set) var systemDisabled: [String: Bool] = [:]

    // MARK: cron

    /// Your crontab.
    private(set) var crontab = Crontab(text: "")

    // MARK: Login items

    /// Login items, or `nil` until first loaded. `sfltool` takes a few seconds.
    private(set) var loginItems: LoginItems?
    /// Whether login items are loading.
    private(set) var isLoadingLoginItems = false

    // MARK: Scripts

    /// The scripts in the library folder.
    private(set) var scripts: [Script] = []
    /// Script runs, newest first.
    var runs: [ScriptRun] = []
    /// Running script processes, by run ID.
    var processes: [UUID: Process] = [:]

    // MARK: Environment

    /// Your home folder.
    let home = FileManager.default.homeDirectoryForCurrentUser
    /// Your login shell's PATH, for new jobs and script runs.
    private(set) var loginPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    /// The app's preferences.
    let preferences = Preferences()
    /// Sends failure notifications.
    let notifier = Notifier()

    /// Makes the model and starts watching.
    init() {
        // Launch arguments such as `-section cron` land in UserDefaults'
        // argument domain, which lets screenshots open a given screen.
        if let raw = UserDefaults.standard.string(forKey: "section"), let section = SidebarSection(rawValue: raw) {
            self.section = section
        }
        runs = RunHistory.load()
        // A `Task` started in `init` runs after it returns. `[weak self]`
        // avoids keeping the model alive just for this loop; the model lives
        // as long as the app anyway, but the loop shouldn't be what keeps it.
        Task { [weak self] in
            guard let self else { return }
            self.loginPath = await Shell.loginPath()
            await self.watch()
        }
    }

    /// Refreshes everything once, then the fast-changing parts every few seconds.
    private func watch() async {
        await refreshAll()
        openFromLaunchArguments()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            await refreshFast()
        }
    }

    /// Opens the screen named by launch arguments, so screenshots need no clicks:
    /// `-select <label>` selects a job, `-edit YES` opens its editor,
    /// `-script <file> [-run YES]` selects (and runs) a script, and
    /// `-new job|cron|script` opens a new-item sheet.
    private func openFromLaunchArguments() {
        let defaults = UserDefaults.standard
        if let label = defaults.string(forKey: "select"),
           let job = (userJobs + globalJobs).first(where: { $0.label == label }) {
            section = job.domain == .userAgent ? .agents : .global
            // The section change clears the selection after this update, so select on the next one.
            Task {
                selection = .job(job.id)
                if defaults.bool(forKey: "edit") { edit(job) }
            }
        }
        if let name = defaults.string(forKey: "script"), let script = scripts.first(where: { $0.name == name }) {
            section = .scripts
            Task {
                selection = .script(script.id)
                if defaults.bool(forKey: "run") { run(script) }
            }
        }
        switch defaults.string(forKey: "new") {
        case "job": newJob()
        case "cron": newCronJob()
        case "script": editor = .newScript
        default: break
        }
    }

    /// Reloads everything: plists, statuses, crontab, scripts, and login items if shown.
    func refreshAll() async {
        let global = [JobDomain.globalAgent, .globalDaemon].map { LaunchJob.load(domain: $0, folder: $0.folder(home: home)) }
        globalJobs = global.flatMap(\.jobs)
        brokenPlists = global.reduce(into: [:]) { $0.merge($1.failures) { first, _ in first } }
        systemStatus = await Launchctl.systemServices()
        systemDisabled = await Launchctl.disabledOverrides(domain: "system")
        if !appleJobs.isEmpty || section == .apple { loadAppleJobs() }
        if loginItems != nil || section == .loginItems { await loadLoginItems() }
        await refreshFast()
    }

    /// Reloads the cheap things: your agents, their status, the crontab and the scripts.
    func refreshFast() async {
        let user = LaunchJob.load(domain: .userAgent, folder: JobDomain.userAgent.folder(home: home))
        // Assign only on change: every assignment to an `@Observable`
        // property re-renders the views that read it.
        if user.jobs != userJobs { userJobs = user.jobs }
        for (url, reason) in user.failures { brokenPlists[url] = reason }

        let status = await Launchctl.userServices()
        notifyFailures(old: userStatus, new: status)
        if status != userStatus { userStatus = status }
        let disabled = await Launchctl.disabledOverrides(domain: Launchctl.userDomain)
        if disabled != userDisabled { userDisabled = disabled }

        let cron = Crontab(text: await CrontabStore.read())
        if cron != crontab { crontab = cron }

        let library = Script.load(folder: preferences.scriptsFolder)
        if library != scripts { scripts = library }
    }

    /// Re-reads the script library folder.
    func reloadScripts() {
        scripts = Script.load(folder: preferences.scriptsFolder)
    }

    /// Reads macOS's own jobs. About 900 files, so only on demand.
    func loadAppleJobs() {
        appleJobs = [JobDomain.appleAgent, .appleDaemon].flatMap { LaunchJob.load(domain: $0, folder: $0.folder(home: home)).jobs }
    }

    /// Reads login items from `sfltool dumpbtm`.
    func loadLoginItems() async {
        guard !isLoadingLoginItems else { return }
        isLoadingLoginItems = true
        // `defer` runs when the function returns, however it returns.
        defer { isLoadingLoginItems = false }
        let dump = (try? await Shell.run("/usr/bin/sfltool", ["dumpbtm"]).stdout) ?? ""
        loginItems = LoginItems(items: BackgroundItem.parse(dump: dump, uid: Int(getuid())))
    }

    // MARK: Derived state

    /// Every launchd job Cadence knows about.
    var allJobs: [LaunchJob] { userJobs + globalJobs + appleJobs }

    /// Finds a job by ID.
    ///
    /// - Parameter id: The job's ID (its plist path).
    /// - Returns: The job, or `nil` if it's gone.
    func job(id: String) -> LaunchJob? {
        allJobs.first { $0.id == id }
    }

    /// The state of a job, from launchd's lists.
    ///
    /// - Parameter job: The job.
    /// - Returns: Running, failed, disabled and so on.
    func state(of job: LaunchJob) -> JobState {
        let daemon = job.domain.isDaemon
        let status = daemon ? systemStatus[job.label] : userStatus[job.label]
        let override = daemon ? systemDisabled[job.label] : userDisabled[job.label]
        // An explicit override wins; otherwise the plist's own `Disabled` key counts.
        return JobState(status: status, isDisabled: override ?? job.disabledInPlist)
    }

    /// Jobs you can act on whose last run failed: yours and those apps installed.
    var failingJobs: [LaunchJob] {
        (userJobs + globalJobs).filter {
            if case .failed = state(of: $0) { true } else { false }
        }
    }

    /// The coming week of timed runs, skipping disabled jobs.
    var upcoming: [UpcomingRun] {
        let active = (userJobs + globalJobs).filter { state(of: $0) != .disabled }
        return UpcomingRun.list(jobs: active, cronJobs: crontab.jobs, now: .now)
    }

    /// Filters items by the search field.
    ///
    /// - Parameters:
    ///   - items: The items.
    ///   - text: The searchable text of one item.
    /// - Returns: The matching items; all of them when the field is empty.
    func filtered<Item>(_ items: [Item], by text: (Item) -> String) -> [Item] {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return items }
        return items.filter { text($0).localizedCaseInsensitiveContains(query) }
    }

    /// Runs an action and shows its error, if any, in an alert.
    ///
    /// - Parameter action: The work to do.
    func perform(_ action: () async throws -> Void) async {
        // `do`/`catch` catches anything the closure throws.
        do {
            try await action()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Posts a notification for each of your jobs whose last exit just turned non-zero.
    ///
    /// - Parameters:
    ///   - old: The previous poll's statuses. Empty on the first poll, which never notifies.
    ///   - new: This poll's statuses.
    private func notifyFailures(old: [String: ServiceStatus], new: [String: ServiceStatus]) {
        guard !old.isEmpty, preferences.notifyOnFailure else { return }
        for job in userJobs + globalJobs {
            guard let code = new[job.label]?.lastExitStatus, code != 0,
                  old[job.label]?.lastExitStatus != code
            else { continue }
            notifier.post(title: "\(job.displayName) failed", body: LaunchctlOutput.describeExit(code), jobID: job.id)
        }
    }
}
