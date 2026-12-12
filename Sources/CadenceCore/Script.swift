import Foundation

/// A file in the script library.
public struct Script: Identifiable, Hashable, Sendable {
    /// The file.
    public var url: URL
    /// The interpreter named on the `#!` line, such as `bash` or `python3`.
    public var interpreter: String?
    /// The first comment after the `#!` line, used as a description.
    public var summary: String?
    /// Whether the file has its execute bit set. launchd and Cadence can only run executable scripts.
    public var isExecutable: Bool
    /// When the file last changed.
    public var modified: Date

    /// The path is the identity: two scripts can't share one.
    public var id: String { url.path }

    /// The file name, without the folder.
    public var name: String { url.lastPathComponent }

    /// Makes a script.
    ///
    /// - Parameters:
    ///   - url: The file.
    ///   - interpreter: The `#!` interpreter.
    ///   - summary: The description comment.
    ///   - isExecutable: Whether the execute bit is set.
    ///   - modified: The modification date.
    public init(url: URL, interpreter: String?, summary: String?, isExecutable: Bool, modified: Date) {
        self.url = url
        self.interpreter = interpreter
        self.summary = summary
        self.isExecutable = isExecutable
        self.modified = modified
    }

    /// Reads the scripts in a folder. Hidden files and subfolders are skipped.
    ///
    /// - Parameter folder: The library folder.
    /// - Returns: The scripts, sorted by name.
    public static func load(folder: URL) -> [Script] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return files.compactMap { url -> Script? in
            // `try?` turns a failed read into `nil`, and `guard` skips that file.
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else {
                return nil
            }
            // Only the first 4 KB is needed for the header.
            let head = (try? FileHandle(forReadingFrom: url)).flatMap { handle in
                defer { try? handle.close() }
                return try? handle.read(upToCount: 4_096)
            }
            let text = head.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return Script(
                url: url,
                interpreter: interpreter(fromHeader: text),
                summary: summary(fromHeader: text),
                isExecutable: FileManager.default.isExecutableFile(atPath: url.path),
                modified: values.contentModificationDate ?? .distantPast
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Reads the interpreter from a `#!` line: `#!/bin/bash` → `bash`,
    /// `#!/usr/bin/env python3` → `python3`.
    ///
    /// - Parameter text: The start of the file.
    /// - Returns: The interpreter's name, or `nil` without a `#!` line.
    public static func interpreter(fromHeader text: String) -> String? {
        guard text.hasPrefix("#!") else { return nil }
        let firstLine = text.dropFirst(2).prefix { $0 != "\n" }
        let words = firstLine.split(whereSeparator: \.isWhitespace)
        guard let program = words.first else { return nil }
        let name = program.split(separator: "/").last.map(String.init) ?? String(program)
        if name == "env" {
            // `env -S python3 -u` and `env python3` both name the interpreter in the first non-flag word.
            return words.dropFirst().first { !$0.hasPrefix("-") }.map(String.init)
        }
        return name
    }

    /// Reads the first comment line after the `#!` line as a description.
    ///
    /// Encoding and lint pragmas (`# -*- coding`, `# shellcheck`) are skipped.
    ///
    /// - Parameter text: The start of the file.
    /// - Returns: The comment's text, or `nil`.
    public static func summary(fromHeader text: String) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst(text.hasPrefix("#!") ? 1 : 0)
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            guard trimmed.hasPrefix("#") || trimmed.hasPrefix("//") else { return nil }
            let body = trimmed.drop { $0 == "#" || $0 == "/" }.trimmingCharacters(in: .whitespaces)
            if body.isEmpty || body.hasPrefix("-*-") || body.lowercased().hasPrefix("shellcheck") { continue }
            return body
        }
        return nil
    }

    /// A starter script for File › New Script.
    ///
    /// - Parameter description: The description comment.
    /// - Returns: A zsh script that prints a line.
    public static func template(description: String) -> String {
        """
        #!/bin/zsh
        # \(description)

        set -euo pipefail

        echo "Hello from $(basename "$0") at $(date)"

        """
    }
}

/// One run of a script from Cadence, kept in the run history.
///
/// `Codable` lets `JSONEncoder` save the history without hand-written code.
public struct ScriptRun: Identifiable, Codable, Hashable, Sendable {
    /// The run's ID.
    public var id: UUID
    /// The script's path.
    public var scriptPath: String
    /// When it started.
    public var started: Date
    /// When it ended, or `nil` while it runs.
    public var ended: Date?
    /// The exit status, or `nil` while it runs.
    public var exitStatus: Int32?
    /// Standard output and error, interleaved, trimmed to the last ``outputLimit`` characters.
    public var output: String

    /// The most output a run keeps.
    public static let outputLimit = 200_000

    /// Starts a run record.
    ///
    /// - Parameters:
    ///   - scriptPath: The script's path.
    ///   - started: When it started.
    public init(scriptPath: String, started: Date) {
        id = UUID()
        self.scriptPath = scriptPath
        self.started = started
        output = ""
    }

    /// Whether the run has finished.
    public var isFinished: Bool { ended != nil }

    /// Whether it finished with status 0.
    public var succeeded: Bool { exitStatus == 0 }

    /// How long it ran, or has run so far.
    ///
    /// - Parameter now: The current time, for runs still going.
    /// - Returns: The duration in seconds.
    public func duration(now: Date = .now) -> TimeInterval {
        (ended ?? now).timeIntervalSince(started)
    }

    /// Adds output, dropping the oldest text past ``outputLimit``.
    ///
    /// - Parameter text: New output.
    public mutating func append(_ text: String) {
        output += text
        if output.count > Self.outputLimit {
            output = String(output.suffix(Self.outputLimit))
        }
    }
}
