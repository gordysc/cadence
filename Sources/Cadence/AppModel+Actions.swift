import AppKit
import CadenceCore
import Foundation

// Actions live in an extension to keep AppModel.swift about state. An
// extension adds methods to a type declared elsewhere; it can't add stored
// properties, which is why all the state stays in the main declaration.

// MARK: - launchd jobs

extension AppModel {
    /// Whether Cadence can edit or delete a job: only your own agents.
    ///
    /// - Parameter job: The job.
    /// - Returns: `true` for `~/Library/LaunchAgents` jobs.
    func canEdit(_ job: LaunchJob) -> Bool {
        job.domain == .userAgent
    }

    /// Whether Cadence can run, enable or disable a job. Agents run in your
    /// session, so their switches need no password; daemons and macOS's own
    /// services do, so Cadence leaves them alone.
    ///
    /// - Parameter job: The job.
    /// - Returns: `true` for your agents and those apps installed.
    func canControl(_ job: LaunchJob) -> Bool {
        job.domain == .userAgent || job.domain == .globalAgent
    }

    /// Opens the editor for a new job.
    ///
    /// - Parameter script: A script to run, if scheduling one from the library.
    func newJob(running script: Script? = nil) {
        var draft = JobDraft.newJob(home: home, path: loginPath)
        if let script {
            draft.name = script.url.deletingPathExtension().lastPathComponent
            draft.action = .program
            draft.program = script.url.path
            draft.workingDirectory = script.url.deletingLastPathComponent().path
        }
        editor = .job(draft: draft, original: nil)
    }

    /// Opens the editor for an existing job.
    ///
    /// - Parameter job: The job.
    func edit(_ job: LaunchJob) {
        editor = .job(draft: JobDraft(job: job), original: job)
    }

    /// Writes a job's plist and reloads it in launchd.
    ///
    /// - Parameters:
    ///   - draft: The editor's fields.
    ///   - original: The job being edited, or `nil` for a new one.
    /// - Throws: File or launchctl errors.
    func save(_ draft: JobDraft, original: LaunchJob?) async throws {
        let plist = draft.apply(to: original?.plist ?? [:])
        let label = draft.label.trimmingCharacters(in: .whitespaces)
        let folder = JobDomain.userAgent.folder(home: home)
        let url = folder.appending(path: "\(label).plist")

        // Make the log folder, or launchd silently drops the output.
        for path in [draft.standardOutPath, draft.standardErrorPath] where !path.isEmpty {
            try FileManager.default.createDirectory(at: URL(filePath: path).deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        }

        // Unload the old version first; launchd keeps the copy it loaded,
        // so a changed file only takes effect after a reload.
        let wasDisabled = original.map { state(of: $0) == .disabled } ?? false
        if let original, state(of: original).isLoaded {
            try await Launchctl.unload(label: original.label)
        }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try PlistCoding.encode(plist).write(to: url, options: .atomic)
        // A renamed label means a new file name; remove the old file.
        if let original, original.url != url {
            try FileManager.default.removeItem(at: original.url)
        }

        if !wasDisabled {
            try await Launchctl.setEnabled(label: label, true)
            try await Launchctl.load(url)
        }
        await refreshFast()
        section = .agents
        selection = .job(url.path)
    }

    /// Starts a job now, loading it first if needed.
    ///
    /// - Parameter job: The job.
    func runNow(_ job: LaunchJob) async {
        await perform {
            if !state(of: job).isLoaded {
                try await Launchctl.load(job.url)
            }
            try await Launchctl.start(label: job.label)
            // Give launchd a moment so the status shows "Running".
            try? await Task.sleep(for: .milliseconds(300))
            await refreshFast()
        }
    }

    /// Stops a running job.
    ///
    /// - Parameter job: The job.
    func stop(_ job: LaunchJob) async {
        await perform {
            try await Launchctl.stop(label: job.label)
            try? await Task.sleep(for: .milliseconds(300))
            await refreshFast()
        }
    }

    /// Turns a job on (enable + load) or off (disable + unload).
    ///
    /// - Parameters:
    ///   - job: The job.
    ///   - enabled: The new setting.
    func setEnabled(_ job: LaunchJob, _ enabled: Bool) async {
        await perform {
            try await Launchctl.setEnabled(label: job.label, enabled)
            let loaded = state(of: job).isLoaded
            if enabled && !loaded {
                try await Launchctl.load(job.url)
            } else if !enabled && loaded {
                try await Launchctl.unload(label: job.label)
            }
            await refreshFast()
        }
    }

    /// Unloads a job and moves its plist to the Trash, where you can get it back.
    ///
    /// - Parameter job: The job.
    func delete(_ job: LaunchJob) async {
        await perform {
            if state(of: job).isLoaded {
                try await Launchctl.unload(label: job.label)
            }
            try FileManager.default.trashItem(at: job.url, resultingItemURL: nil)
            selection = nil
            await refreshFast()
        }
    }

    /// Opens a job's plist in the default text editor.
    ///
    /// - Parameter job: The job.
    func openPlist(_ job: LaunchJob) {
        openInTextEditor(job.url)
    }
}

// MARK: - cron

extension AppModel {
    /// Opens the editor for a new cron job.
    func newCronJob() {
        editor = .cron(CronJob(expression: "0 9 * * *", command: ""))
    }

    /// Saves a cron job and writes the crontab.
    ///
    /// - Parameter job: The job; a negative ID adds it.
    /// - Throws: crontab's error.
    func save(_ job: CronJob) async throws {
        // Re-read first so edits made elsewhere since the last poll aren't lost.
        var crontab = Crontab(text: await CrontabStore.read())
        crontab.save(job)
        try await CrontabStore.write(crontab)
        await refreshFast()
        section = .cron
        // A new job got the next line number; find it by its line.
        selection = crontab.jobs.last(where: { $0.line == job.line }).map { .cron($0.id) }
    }

    /// Turns a cron job on or off by commenting it out.
    ///
    /// - Parameters:
    ///   - job: The job.
    ///   - enabled: The new setting.
    func setEnabled(_ job: CronJob, _ enabled: Bool) async {
        var changed = job
        changed.isEnabled = enabled
        await perform { try await save(changed) }
    }

    /// Removes a cron job.
    ///
    /// - Parameter job: The job.
    func delete(_ job: CronJob) async {
        await perform {
            var crontab = Crontab(text: await CrontabStore.read())
            crontab.remove(id: job.id)
            try await CrontabStore.write(crontab)
            selection = nil
            await refreshFast()
        }
    }

    /// Runs a cron job's command now, as a script run, so its output shows in Cadence.
    ///
    /// - Parameter job: The job.
    func runNow(_ job: CronJob) {
        startRun(label: job.command, executable: "/bin/sh", arguments: ["-c", job.command], directory: home)
    }
}

// MARK: - Scripts

extension AppModel {
    /// Runs a script from the library.
    ///
    /// - Parameter script: The script. It must be executable.
    func run(_ script: Script) {
        startRun(label: script.url.path, executable: script.url.path, arguments: [],
                 directory: script.url.deletingLastPathComponent())
    }

    /// Starts a process and streams its output into a new run.
    ///
    /// - Parameters:
    ///   - label: What the run history shows: a script path or a command.
    ///   - executable: The program to start.
    ///   - arguments: Its arguments.
    ///   - directory: The working directory.
    func startRun(label: String, executable: String, arguments: [String], directory: URL) {
        let run = ScriptRun(scriptPath: label, started: .now)
        let id = run.id
        runs.insert(run, at: 0)

        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = loginPath
        process.environment = environment

        // One pipe for both streams keeps stdout and stderr in the order they were written.
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        // These handlers run on background threads. They capture only the
        // run's ID (a value) and hop to the main actor to change state.
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self?.appendOutput(text, to: id) }
        }
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            // Read what's left after the process exits, then stop the handler.
            pipe.fileHandleForReading.readabilityHandler = nil
            let rest = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in self?.finishRun(id, status: status, trailingOutput: rest) }
        }

        do {
            try process.run()
            processes[id] = process
        } catch {
            finishRun(id, status: 127, trailingOutput: "Couldn't start \(executable): \(error.localizedDescription)\n")
        }
    }

    /// Adds output to a run.
    ///
    /// - Parameters:
    ///   - text: The new output.
    ///   - id: The run.
    private func appendOutput(_ text: String, to id: UUID) {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
        runs[index].append(text)
    }

    /// Records a run's end and saves the history.
    ///
    /// - Parameters:
    ///   - id: The run.
    ///   - status: The exit status.
    ///   - trailingOutput: Output read after exit.
    private func finishRun(_ id: UUID, status: Int32, trailingOutput: String) {
        processes[id] = nil
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
        runs[index].append(trailingOutput)
        runs[index].ended = .now
        runs[index].exitStatus = status
        RunHistory.save(runs)
    }

    /// Stops a running script with SIGTERM.
    ///
    /// - Parameter run: The run.
    func stop(_ run: ScriptRun) {
        processes[run.id]?.terminate()
    }

    /// Runs of one script or command, newest first.
    ///
    /// - Parameter path: The script path or command.
    /// - Returns: The runs.
    func runs(for path: String) -> [ScriptRun] {
        runs.filter { $0.scriptPath == path }
    }

    /// Creates a script from the template and selects it.
    ///
    /// - Parameters:
    ///   - name: The file name. `.sh` is added if there's no extension.
    ///   - description: The description comment.
    /// - Throws: File errors, or if the name is taken.
    func createScript(name: String, description: String) throws {
        let fileName = name.contains(".") ? name : "\(name).sh"
        let url = preferences.scriptsFolder.appending(path: fileName)
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: url.path])
        }
        try FileManager.default.createDirectory(at: preferences.scriptsFolder, withIntermediateDirectories: true)
        try Script.template(description: description).write(to: url, atomically: true, encoding: .utf8)
        // 0o755: you can read, write and run it; others can read and run it.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        reloadScripts()
        section = .scripts
        selection = .script(url.path)
    }

    /// Sets a script's execute bit.
    ///
    /// - Parameter script: The script.
    func makeExecutable(_ script: Script) async {
        await perform {
            let attributes = try FileManager.default.attributesOfItem(atPath: script.url.path)
            let mode = (attributes[.posixPermissions] as? Int) ?? 0o644
            // `|` with 0o111 adds the execute bit for owner, group and others.
            try FileManager.default.setAttributes([.posixPermissions: mode | 0o111], ofItemAtPath: script.url.path)
            await refreshFast()
        }
    }

    /// Saves a script's edited source.
    ///
    /// - Parameters:
    ///   - script: The script.
    ///   - source: The new text.
    /// - Throws: File errors.
    func save(_ script: Script, source: String) throws {
        // Writing in place (not atomically) keeps the file's permissions.
        let handle = try FileHandle(forWritingTo: script.url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(source.utf8))
    }

    /// Moves a script to the Trash.
    ///
    /// - Parameter script: The script.
    func delete(_ script: Script) async {
        await perform {
            try FileManager.default.trashItem(at: script.url, resultingItemURL: nil)
            selection = nil
            await refreshFast()
        }
    }

    /// Chooses a new library folder.
    ///
    /// - Parameter folder: The folder.
    func setScriptsFolder(_ folder: URL) {
        preferences.scriptsFolder = folder
        reloadScripts()
    }
}

// MARK: - Files

extension AppModel {
    /// Opens a file in your default text editor, never in the app that would run it.
    ///
    /// Opening a `.sh` or `.command` file normally runs it in Terminal, so
    /// Cadence asks for the app that edits plain text instead.
    ///
    /// - Parameter url: The file.
    func openInTextEditor(_ url: URL) {
        let editor = NSWorkspace.shared.urlForApplication(toOpen: .plainText)
            ?? URL(filePath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Shows a file in Finder.
    ///
    /// - Parameter path: The file's path.
    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }
}
