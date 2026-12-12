import Foundation

/// Where a launchd job's plist lives. That decides who runs it and whether Cadence may edit it.
public enum JobDomain: String, CaseIterable, Hashable, Sendable {
    /// `~/Library/LaunchAgents`: runs as you while you are logged in. Cadence edits these.
    case userAgent
    /// `/Library/LaunchAgents`: installed by apps for every user; runs as you.
    case globalAgent
    /// `/Library/LaunchDaemons`: installed by apps; runs as root at boot.
    case globalDaemon
    /// `/System/Library/LaunchAgents`: part of macOS.
    case appleAgent
    /// `/System/Library/LaunchDaemons`: part of macOS.
    case appleDaemon

    /// The folder this domain's plists live in.
    ///
    /// - Parameter home: The user's home folder.
    /// - Returns: The folder's URL.
    public func folder(home: URL) -> URL {
        switch self {
        case .userAgent: home.appending(path: "Library/LaunchAgents", directoryHint: .isDirectory)
        case .globalAgent: URL(filePath: "/Library/LaunchAgents", directoryHint: .isDirectory)
        case .globalDaemon: URL(filePath: "/Library/LaunchDaemons", directoryHint: .isDirectory)
        case .appleAgent: URL(filePath: "/System/Library/LaunchAgents", directoryHint: .isDirectory)
        case .appleDaemon: URL(filePath: "/System/Library/LaunchDaemons", directoryHint: .isDirectory)
        }
    }

    /// Daemons run in the `system` launchd domain; agents run in your `gui/<uid>` domain.
    public var isDaemon: Bool {
        self == .globalDaemon || self == .appleDaemon
    }

    /// Only your own agents can be changed without an administrator password.
    public var isEditable: Bool {
        self == .userAgent
    }

    /// A short name for the UI.
    public var title: String {
        switch self {
        case .userAgent: "Your Agent"
        case .globalAgent: "Global Agent"
        case .globalDaemon: "Global Daemon"
        case .appleAgent: "macOS Agent"
        case .appleDaemon: "macOS Daemon"
        }
    }
}

/// A launchd job: one plist file and what it says.
///
/// The plist dictionary is the single source of truth. Every typed property
/// below reads from it, so keys that Cadence doesn't know about survive an
/// edit untouched.
public struct LaunchJob: Identifiable, Hashable, Sendable {
    /// The plist file.
    public var url: URL
    /// Which folder the file is in.
    public var domain: JobDomain
    /// The file's contents.
    public var plist: [String: PlistValue]

    /// Makes a job from a parsed plist.
    ///
    /// - Parameters:
    ///   - url: The plist file.
    ///   - domain: Which folder the file is in.
    ///   - plist: The file's top-level dictionary.
    public init(url: URL, domain: JobDomain, plist: [String: PlistValue]) {
        self.url = url
        self.domain = domain
        self.plist = plist
    }

    /// Two jobs with the same label would clash in launchd, but two files can
    /// still claim one label, so the file path is the identity.
    public var id: String { url.path }

    /// The job's launchd label, or the file name if the plist has none.
    public var label: String {
        plist["Label"]?.string ?? url.deletingPathExtension().lastPathComponent
    }

    /// The friendly name Cadence stored, or the label.
    public var displayName: String {
        plist[JobDraft.nameKey]?.string ?? label
    }

    /// The executable plus its arguments, as launchd will run them.
    ///
    /// launchd uses `Program` as the executable when it is set; otherwise the
    /// first element of `ProgramArguments`.
    public var commandLine: [String] {
        let arguments = plist["ProgramArguments"]?.strings ?? []
        if let program = plist["Program"]?.string {
            // With both keys, `ProgramArguments[0]` becomes argv[0] only.
            return [program] + arguments.dropFirst()
        }
        return arguments
    }

    /// The executable's path, if any.
    public var executable: String? {
        commandLine.first
    }

    /// The `.app` bundle the executable lives in, if it lives in one.
    ///
    /// Used to show the owning app's icon and name.
    public var enclosingApp: URL? {
        guard let executable else { return nil }
        var url = URL(filePath: executable)
        // Walk up the path until a folder ends in ".app".
        while url.pathComponents.count > 1 {
            if url.pathExtension == "app" { return url }
            url.deleteLastPathComponent()
        }
        return nil
    }

    /// The shell command, when the job runs `<shell> -c "<command>"`.
    ///
    /// Cadence writes "Run a shell command" jobs in this shape and reads them back the same way.
    public var shellCommand: String? {
        let line = commandLine
        guard line.count == 3, JobDraft.shells.contains(line[0]), line[1] == "-c" || line[1] == "-lc" else {
            return nil
        }
        return line[2]
    }

    /// When launchd starts the job.
    public var schedule: Schedule {
        Schedule(plist: plist)
    }

    /// The file launchd sends standard output to.
    public var standardOutPath: String? { plist["StandardOutPath"]?.string }
    /// The file launchd sends standard error to.
    public var standardErrorPath: String? { plist["StandardErrorPath"]?.string }
    /// The folder the job runs in.
    public var workingDirectory: String? { plist["WorkingDirectory"]?.string }
    /// Extra environment variables.
    public var environment: [String: String] {
        plist["EnvironmentVariables"]?.dictionary?.compactMapValues(\.string) ?? [:]
    }

    /// The plist's own `Disabled` key. `launchctl disable` overrides it.
    public var disabledInPlist: Bool {
        plist["Disabled"]?.bool ?? false
    }

    /// The bundle IDs of apps that own this job, from `AssociatedBundleIdentifiers`.
    public var associatedBundleIdentifiers: [String] {
        if let single = plist["AssociatedBundleIdentifiers"]?.string { return [single] }
        return plist["AssociatedBundleIdentifiers"]?.strings ?? []
    }

    /// Loads every job in a folder.
    ///
    /// Files that fail to parse come back as errors next to the jobs, so the
    /// UI can show them instead of hiding them.
    ///
    /// - Parameters:
    ///   - domain: The folder's domain.
    ///   - folder: The folder to read.
    /// - Returns: The jobs sorted by display name, and the files that failed.
    public static func load(domain: JobDomain, folder: URL) -> (jobs: [LaunchJob], failures: [URL: String]) {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var jobs: [LaunchJob] = []
        var failures: [URL: String] = [:]
        for file in files where file.pathExtension == "plist" {
            // `do`/`catch` keeps one bad file from stopping the rest.
            do {
                let plist = try PlistCoding.decode(Data(contentsOf: file))
                jobs.append(LaunchJob(url: file, domain: domain, plist: plist))
            } catch {
                failures[file] = error.localizedDescription
            }
        }
        jobs.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        return (jobs, failures)
    }
}
