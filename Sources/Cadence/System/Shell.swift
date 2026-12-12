import Foundation

/// Runs command-line tools and collects their output.
enum Shell {
    /// What a finished command produced.
    struct Output: Sendable {
        /// The exit status.
        var status: Int32
        /// Standard output, as UTF-8 text.
        var stdout: String
        /// Standard error, as UTF-8 text.
        var stderr: String
    }

    /// A command that exited with a non-zero status.
    struct Failure: Error, LocalizedError {
        /// The command, for the message.
        var command: String
        /// What it printed on standard error, or its status.
        var message: String

        /// The text alerts show.
        var errorDescription: String? { message }
    }

    /// Runs a tool and waits for it, without blocking the caller's thread.
    ///
    /// - Parameters:
    ///   - path: The executable's full path.
    ///   - arguments: Its arguments.
    ///   - input: Bytes for standard input, if any.
    /// - Returns: The status and output.
    /// - Throws: An error if the tool couldn't start.
    static func run(_ path: String, _ arguments: [String], input: Data? = nil) async throws -> Output {
        // `withCheckedThrowingContinuation` bridges callback-style code into
        // `async`: the function suspends until `resume` is called exactly once.
        try await withCheckedThrowingContinuation { continuation in
            // `Process` blocks while reading pipes, so do the work on a
            // background queue rather than the main thread.
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(filePath: path)
                process.arguments = arguments
                let stdout = Pipe()
                let stderr = Pipe()
                process.standardOutput = stdout
                process.standardError = stderr
                let stdin = input.map { _ in Pipe() }
                process.standardInput = stdin ?? FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: error)
                    return
                }
                if let input, let stdin {
                    stdin.fileHandleForWriting.write(input)
                    try? stdin.fileHandleForWriting.close()
                }

                // Drain both pipes at once. Reading one to the end first can
                // deadlock: if the tool fills the other pipe's buffer, it
                // blocks writing while we block reading.
                let errorBox = DataBox()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global().async {
                    errorBox.data = stderr.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }
                let outData = stdout.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                process.waitUntilExit()

                continuation.resume(returning: Output(
                    status: process.terminationStatus,
                    stdout: String(decoding: outData, as: UTF8.self),
                    stderr: String(decoding: errorBox.data, as: UTF8.self)
                ))
            }
        }
    }

    /// Runs a tool and throws if it exits with a non-zero status.
    ///
    /// - Parameters:
    ///   - path: The executable's full path.
    ///   - arguments: Its arguments.
    ///   - input: Bytes for standard input, if any.
    /// - Returns: Standard output.
    /// - Throws: ``Failure`` with the tool's error text.
    @discardableResult
    static func check(_ path: String, _ arguments: [String], input: Data? = nil) async throws -> String {
        let output = try await run(path, arguments, input: input)
        guard output.status == 0 else {
            let message = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(
                command: ([path] + arguments).joined(separator: " "),
                message: message.isEmpty ? "\(URL(filePath: path).lastPathComponent) exited with status \(output.status)." : message
            )
        }
        return output.stdout
    }

    /// The `PATH` your login shell sets up, so jobs and scripts find the same
    /// tools Terminal does (Homebrew, mise, and so on).
    ///
    /// - Returns: The PATH, or a sensible default if the shell fails.
    static func loginPath() async -> String {
        let fallback = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        // `-l` reads the login files (.zprofile) where PATH is usually set.
        // Print a marker first so stray output from those files is ignored.
        guard let output = try? await run(shell, ["-l", "-c", "printf '\\n__PATH__%s' \"$PATH\""]),
              let line = output.stdout.split(separator: "\n").last(where: { $0.hasPrefix("__PATH__") })
        else { return fallback }
        let path = String(line.dropFirst("__PATH__".count))
        return path.isEmpty ? fallback : path
    }
}

/// A mutable box that crosses threads.
///
/// `@unchecked Sendable` tells Swift we guarantee thread safety ourselves:
/// one thread writes `data`, then signals a `DispatchGroup` before the other
/// reads it, so the two never overlap.
final class DataBox: @unchecked Sendable {
    /// The bytes.
    var data = Data()
}
