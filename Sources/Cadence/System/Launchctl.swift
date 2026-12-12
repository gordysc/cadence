import CadenceCore
import Foundation

/// Talks to launchd through `/bin/launchctl`.
///
/// The parsing lives in `CadenceCore.LaunchctlOutput`; this type only runs
/// the commands.
enum Launchctl {
    /// The tool's path.
    static let path = "/bin/launchctl"

    /// Your GUI session's domain, `gui/<uid>`, where your agents run.
    static var userDomain: String { "gui/\(getuid())" }

    /// A job's service target, `<domain>/<label>`.
    ///
    /// - Parameter job: The job.
    /// - Returns: The target string launchctl expects.
    static func target(_ job: LaunchJob) -> String {
        "\(job.domain.isDaemon ? "system" : userDomain)/\(job.label)"
    }

    /// Status of every job loaded in your session.
    ///
    /// - Returns: Status by label; empty if launchctl fails.
    static func userServices() async -> [String: ServiceStatus] {
        // `try?` turns a failure into `nil`, and `??` substitutes an empty
        // string, so a launchctl hiccup shows jobs as unloaded rather than crashing.
        LaunchctlOutput.parseList((try? await Shell.check(path, ["list"])) ?? "")
    }

    /// Status of every daemon in the system domain. Readable without root.
    ///
    /// - Returns: Status by label.
    static func systemServices() async -> [String: ServiceStatus] {
        LaunchctlOutput.parseDomainServices((try? await Shell.check(path, ["print", "system"])) ?? "")
    }

    /// Disabled overrides for a domain.
    ///
    /// - Parameter domain: `gui/<uid>` or `system`.
    /// - Returns: `true` for disabled labels.
    static func disabledOverrides(domain: String) async -> [String: Bool] {
        LaunchctlOutput.parseDisabled((try? await Shell.check(path, ["print-disabled", domain])) ?? "")
    }

    /// Run count and state for one loaded job.
    ///
    /// - Parameter job: The job.
    /// - Returns: The details, or `nil` if the job isn't loaded.
    static func detail(_ job: LaunchJob) async -> LaunchctlOutput.Detail? {
        guard let text = try? await Shell.check(path, ["print", target(job)]) else { return nil }
        return LaunchctlOutput.parseDetail(text)
    }

    /// Loads a plist into your session (`bootstrap`).
    ///
    /// - Parameter url: The plist.
    /// - Throws: launchctl's error.
    static func load(_ url: URL) async throws {
        try await Shell.check(path, ["bootstrap", userDomain, url.path])
    }

    /// Unloads a job from your session (`bootout`), stopping it if it runs.
    ///
    /// - Parameter label: The job's label.
    /// - Throws: launchctl's error.
    static func unload(label: String) async throws {
        try await Shell.check(path, ["bootout", "\(userDomain)/\(label)"])
    }

    /// Records the job as enabled or disabled. The setting persists across restarts.
    ///
    /// - Parameters:
    ///   - label: The job's label.
    ///   - enabled: The new setting.
    /// - Throws: launchctl's error.
    static func setEnabled(label: String, _ enabled: Bool) async throws {
        try await Shell.check(path, [enabled ? "enable" : "disable", "\(userDomain)/\(label)"])
    }

    /// Starts a loaded job now (`kickstart`). Does nothing if it already runs.
    ///
    /// - Parameter label: The job's label.
    /// - Throws: launchctl's error.
    static func start(label: String) async throws {
        try await Shell.check(path, ["kickstart", "\(userDomain)/\(label)"])
    }

    /// Stops a running job by sending it SIGTERM. launchd may restart it if it keeps it alive.
    ///
    /// - Parameter label: The job's label.
    /// - Throws: launchctl's error.
    static func stop(label: String) async throws {
        try await Shell.check(path, ["kill", "SIGTERM", "\(userDomain)/\(label)"])
    }
}
