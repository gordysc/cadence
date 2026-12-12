import Foundation

/// An entry in macOS's Background Task Management list: what System
/// Settings › General › Login Items shows.
///
/// Read from `sfltool dumpbtm`, which prints the list as text and needs no
/// special permission for your own records.
public struct BackgroundItem: Identifiable, Hashable, Sendable {
    /// The kind of item.
    public enum Kind: Hashable, Sendable {
        /// An app. Enabled apps are the ones under "Open at Login".
        case app
        /// A helper app an app registers to open at login.
        case loginItem
        /// A launchd agent.
        case agent
        /// A launchd daemon.
        case daemon
        /// Anything else: Quick Look plug-ins, Spotlight importers, a developer group, …
        case other(String)
    }

    /// The record's UUID.
    public var id: String
    /// The display name.
    public var name: String
    /// The signing developer, if any.
    public var developer: String?
    /// The kind.
    public var kind: Kind
    /// Whether it's switched on in System Settings.
    public var isEnabled: Bool
    /// BTM's identifier, such as `2.com.example.App`. Children point at their parent's.
    public var identifier: String
    /// The app bundle, plist, or helper path. Helper paths are relative to the parent app.
    public var url: String?
    /// The executable, for agents and daemons.
    public var executablePath: String?
    /// The bundle ID, for apps and helpers.
    public var bundleIdentifier: String?
    /// The owning app's ``identifier``.
    public var parentIdentifier: String?

    /// Parses the records for one user from `sfltool dumpbtm`.
    ///
    /// The dump has one section per user, headed `Records for UID <n> : <uuid>`,
    /// and in it one block per item, headed ` #<n>:`, of `Key: value` lines.
    ///
    /// - Parameters:
    ///   - dump: The command's output.
    ///   - uid: The user whose section to read.
    /// - Returns: The user's items, in dump order.
    public static func parse(dump: String, uid: Int) -> [BackgroundItem] {
        var items: [BackgroundItem] = []
        var fields: [String: String] = [:]
        var inSection = false

        /// Turns the collected fields into an item, then clears them.
        func flush() {
            defer { fields = [:] }
            guard let id = fields["UUID"], let name = fields["Name"], let type = fields["Type"] else { return }
            items.append(BackgroundItem(
                id: id,
                name: name,
                developer: nonNull(fields["Developer Name"]),
                kind: kind(fromType: type),
                isEnabled: isEnabled(disposition: fields["Disposition"] ?? ""),
                identifier: fields["Identifier"] ?? id,
                url: nonNull(fields["URL"]),
                executablePath: nonNull(fields["Executable Path"]),
                bundleIdentifier: nonNull(fields["Bundle Identifier"]),
                parentIdentifier: nonNull(fields["Parent Identifier"])
            ))
        }

        for rawLine in dump.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Records for UID ") {
                flush()
                inSection = line.hasPrefix("Records for UID \(uid) ")
                continue
            }
            guard inSection else { continue }
            if line.hasPrefix("#"), line.hasSuffix(":") {
                flush()
                continue
            }
            // Split on the first ": " only; values such as URLs contain colons.
            guard let separator = line.range(of: ": ") else { continue }
            fields[String(line[..<separator.lowerBound])] = String(line[separator.upperBound...])
        }
        flush()
        return items
    }

    /// Maps a `Type:` value such as `legacy agent (0x10008)` to a kind.
    ///
    /// - Parameter type: The value.
    /// - Returns: The kind.
    static func kind(fromType type: String) -> Kind {
        // Drop the hex flags in parentheses and any "legacy " prefix.
        let word = type.split(separator: "(").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? type
        switch word.replacingOccurrences(of: "legacy ", with: "") {
        case "app": return .app
        case "login item": return .loginItem
        case "agent": return .agent
        case "daemon": return .daemon
        default: return .other(word)
        }
    }

    /// Reads `[enabled, allowed, notified] (0xb)` as enabled.
    ///
    /// - Parameter disposition: The `Disposition:` value.
    /// - Returns: `true` if the item is switched on.
    static func isEnabled(disposition: String) -> Bool {
        let inner = disposition.drop { $0 != "[" }.dropFirst().prefix { $0 != "]" }
        let words = inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return words.contains("enabled") && words.contains("allowed")
    }

    /// Turns the dump's `(null)` into a Swift `nil`.
    ///
    /// - Parameter value: A field's value, if present.
    /// - Returns: The value, or `nil` when missing or `(null)`.
    static func nonNull(_ value: String?) -> String? {
        value == "(null)" ? nil : value
    }
}

/// Login items, arranged the way System Settings arranges them.
public struct LoginItems: Equatable, Sendable {
    /// One app's background helpers.
    public struct Group: Identifiable, Equatable, Sendable {
        /// The owner's BTM identifier, or the helper's own for orphans.
        public var id: String
        /// The owning app, if BTM knows it.
        public var app: BackgroundItem?
        /// The app's login items, agents and daemons.
        public var items: [BackgroundItem]

        /// The name to show: the app's, or the first helper's.
        public var name: String { app?.name ?? items.first?.name ?? id }
    }

    /// Apps under "Open at Login".
    public var openAtLogin: [BackgroundItem]
    /// Helpers under "Allow in the Background", grouped by app.
    public var background: [Group]

    /// Arranges parsed items.
    ///
    /// - Parameter items: Everything from ``BackgroundItem/parse(dump:uid:)``.
    public init(items: [BackgroundItem]) {
        openAtLogin = items
            .filter { $0.kind == .app && $0.isEnabled }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        // `Dictionary(uniqueKeysWithValues:)` would trap on a repeated key, so
        // `uniquingKeysWith` keeps the first app if BTM lists one twice.
        let apps = Dictionary(items.filter { $0.kind == .app }.map { ($0.identifier, $0) },
                              uniquingKeysWith: { first, _ in first })
        let helpers = items.filter { [.loginItem, .agent, .daemon].contains($0.kind) }
        // `Dictionary(grouping:by:)` buckets helpers by their owner's identifier.
        let grouped = Dictionary(grouping: helpers) { $0.parentIdentifier ?? $0.identifier }
        background = grouped
            .map { Group(id: $0.key, app: apps[$0.key], items: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
