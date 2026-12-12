import Foundation

/// What launchd reports about a loaded job.
public struct ServiceStatus: Hashable, Sendable {
    /// The process ID while the job runs.
    public var pid: Int?
    /// How the last run ended: an exit code, or a negative signal number.
    /// `nil` if it hasn't exited since it loaded.
    public var lastExitStatus: Int?

    /// Makes a status.
    ///
    /// - Parameters:
    ///   - pid: The running process, if any.
    ///   - lastExitStatus: How the last run ended, if it has.
    public init(pid: Int? = nil, lastExitStatus: Int? = nil) {
        self.pid = pid
        self.lastExitStatus = lastExitStatus
    }
}

/// A job's state, combined from launchd's list and the disabled overrides.
public enum JobState: Hashable, Sendable {
    /// Running now.
    case running(pid: Int)
    /// Loaded and waiting; the last run (if any) succeeded.
    case idle
    /// Loaded, and the last run failed with this status.
    case failed(status: Int)
    /// Turned off with `launchctl disable`, or `Disabled` in the plist.
    case disabled
    /// Has a plist, but launchd hasn't loaded it.
    case notLoaded

    /// Works out the state.
    ///
    /// - Parameters:
    ///   - status: launchd's status, or `nil` if the job isn't loaded.
    ///   - isDisabled: Whether the job is disabled.
    public init(status: ServiceStatus?, isDisabled: Bool) {
        // `guard let` binds the status or leaves early for unloaded jobs.
        guard let status else {
            self = isDisabled ? .disabled : .notLoaded
            return
        }
        if let pid = status.pid {
            self = .running(pid: pid)
        } else if let code = status.lastExitStatus, code != 0 {
            self = .failed(status: code)
        } else {
            self = .idle
        }
    }

    /// A one- or two-word label.
    public var title: String {
        switch self {
        case .running: "Running"
        case .idle: "Loaded"
        case .failed: "Failed"
        case .disabled: "Disabled"
        case .notLoaded: "Not loaded"
        }
    }

    /// Whether the job is loaded in launchd.
    public var isLoaded: Bool {
        switch self {
        case .running, .idle, .failed: true
        case .disabled, .notLoaded: false
        }
    }
}

/// Parsers for `launchctl`'s text output.
///
/// `launchctl` has no machine-readable mode, so these read the human format.
/// Each takes the whole output as a string so it can be tested with saved text.
public enum LaunchctlOutput {
    /// Parses `launchctl list`: a header, then `PID<TAB>Status<TAB>Label` rows.
    ///
    /// - Parameter text: The command's output.
    /// - Returns: Status by label.
    public static func parseList(_ text: String) -> [String: ServiceStatus] {
        var result: [String: ServiceStatus] = [:]
        for line in text.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard columns.count == 3 else { continue }
            // `Int("-")` is `nil`, which is exactly "no PID" or "never exited".
            result[String(columns[2])] = ServiceStatus(pid: Int(columns[0]), lastExitStatus: Int(columns[1]))
        }
        return result
    }

    /// Parses the `services = { … }` block of `launchctl print system`.
    ///
    /// Each row is `<pid> <last exit> <label>`; a PID of 0 means not running
    /// and `-` means never exited.
    ///
    /// - Parameter text: The command's output.
    /// - Returns: Status by label.
    public static func parseDomainServices(_ text: String) -> [String: ServiceStatus] {
        var result: [String: ServiceStatus] = [:]
        var inServices = false
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "services = {" {
                inServices = true
                continue
            }
            guard inServices else { continue }
            if trimmed == "}" { break }
            let columns = trimmed.split(whereSeparator: \.isWhitespace)
            guard columns.count >= 3, let pid = Int(columns[0]) else { continue }
            result[String(columns[2])] = ServiceStatus(pid: pid == 0 ? nil : pid,
                                                       lastExitStatus: Int(columns[1]))
        }
        return result
    }

    /// Parses `launchctl print-disabled <domain>`: rows like `"label" => disabled`.
    ///
    /// - Parameter text: The command's output.
    /// - Returns: `true` for disabled labels, `false` for ones explicitly enabled.
    public static func parseDisabled(_ text: String) -> [String: Bool] {
        var result: [String: Bool] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let label = parts[0].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            // Older macOS prints `true`/`false` instead of `disabled`/`enabled`.
            result[label] = value == "disabled" || value == "true"
        }
        return result
    }

    /// Details from `launchctl print <domain>/<label>`.
    public struct Detail: Hashable, Sendable {
        /// "running", "not running", "spawn scheduled" and so on.
        public var state: String?
        /// How many times the job has started since it loaded.
        public var runs: Int?
        /// The last exit, as launchd words it: a number or "(never exited)".
        public var lastExitCode: String?
        /// The running process.
        public var pid: Int?
    }

    /// Reads the top-level `key = value` lines of `launchctl print <service>`.
    ///
    /// Nested blocks repeat keys such as `state`, so only lines at the first
    /// indent level count.
    ///
    /// - Parameter text: The command's output.
    /// - Returns: The details found.
    public static func parseDetail(_ text: String) -> Detail {
        var detail = Detail()
        for line in text.split(separator: "\n") {
            // Top-level keys are indented by exactly one tab.
            guard line.hasPrefix("\t"), !line.hasPrefix("\t\t") else { continue }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "state": detail.state = parts[1]
            case "runs": detail.runs = Int(parts[1])
            case "last exit code": detail.lastExitCode = parts[1]
            case "pid": detail.pid = Int(parts[1])
            default: break
            }
        }
        return detail
    }

    /// Explains an exit status in words.
    ///
    /// - Parameter status: An exit code, or a negative signal number as `launchctl list` shows it.
    /// - Returns: Text such as "Exited with code 1" or "Killed by SIGKILL".
    public static func describeExit(_ status: Int) -> String {
        guard status < 0 else { return "Exited with code \(status)" }
        let names = [1: "SIGHUP", 2: "SIGINT", 3: "SIGQUIT", 4: "SIGILL", 5: "SIGTRAP", 6: "SIGABRT",
                     9: "SIGKILL", 10: "SIGBUS", 11: "SIGSEGV", 13: "SIGPIPE", 14: "SIGALRM", 15: "SIGTERM"]
        return "Killed by \(names[-status] ?? "signal \(-status)")"
    }
}
