# Cadence

Cadence is a macOS app for the jobs that run on your Mac: launchd agents, cron jobs, scripts and login items.

## Features

- **Launch agents:** Cadence lists the jobs in `~/Library/LaunchAgents` and shows the state, the schedule, the next run and the log of each job. You can run, stop, enable, disable, edit and delete a job. The editor writes standard launchd plists, and it keeps the keys that it does not show.
- **Cron jobs:** Cadence reads and writes your crontab. To disable a cron job, Cadence puts a comment marker in front of the line. Other lines in the crontab do not change.
- **Scripts:** The script library is a folder of your scripts. You can run a script and see its output live. You can edit the script in Cadence and put it on a schedule with one click.
- **Up Next:** A timeline of the timed runs of all jobs in the next 7 days.
- **Needs Attention:** The jobs whose last run failed. Cadence can send a notification when a job fails.
- **Login items:** The "Open at Login" apps and the background helpers that System Settings shows. This list is read-only.
- **Installed by apps:** The agents and daemons that apps put in `/Library`. You can run, enable and disable these agents. Daemons are read-only, because they need an administrator.
- **Menu bar:** A menu bar item shows the health of your jobs, the next runs, and the failed jobs.

Cadence has no daemon of its own. Your jobs are plain launchd plists and crontab lines. They continue to run if you remove Cadence.

Keyboard shortcuts:

| Shortcut | Action                            |
| -------- | --------------------------------- |
| ⌘N       | New launch agent                  |
| ⌥⌘N      | New cron job                      |
| ⇧⌘N      | New script                        |
| ⌘R       | Refresh                           |
| ⌘↩       | Run the selected script           |
| ⌘S       | Save the script in the Source tab |

## How Cadence talks to macOS

| Area        | Source                                                                     |
| ----------- | -------------------------------------------------------------------------- |
| Job state   | `launchctl list`, `launchctl print system`, `launchctl print-disabled`     |
| Job details | `launchctl print gui/<uid>/<label>`                                        |
| Actions     | `launchctl bootstrap`, `bootout`, `enable`, `disable`, `kickstart`, `kill` |
| Cron        | `crontab -l` and `crontab -`                                               |
| Login items | `sfltool dumpbtm`                                                          |

New jobs get the `PATH` of your login shell. Thus a job finds the same tools as Terminal, for example Homebrew tools. New jobs write their output to `~/Library/Logs/Cadence/<label>.log`.

The first time that Cadence writes your crontab, macOS can ask you to let Cadence "administer your computer". This is the usual protection for cron. To let cron jobs use protected folders, give `/usr/sbin/cron` Full Disk Access in System Settings.

Cadence keeps its settings in the `local.cadence.Cadence` defaults domain. The script library is `~/Library/Application Support/Cadence/Scripts` by default. You can select a different folder in Settings.

## Build from source

You must have macOS 15 or later, and Xcode with Swift 6.

1. Open Terminal in the project folder.
2. Type `make install`.

The command builds the app, copies it to `/Applications`, and opens it.

Other `make` targets:

| Target       | Result                                     |
| ------------ | ------------------------------------------ |
| `make app`   | Builds `build/Cadence.app`.                |
| `make run`   | Builds the app and opens it from `build/`. |
| `make test`  | Runs the unit tests.                       |
| `make icon`  | Makes `Resources/AppIcon.icns` again.      |
| `make clean` | Removes the build output.                  |

## Layout

- `Sources/CadenceCore`: The tested logic. It parses plists, crontabs and `launchctl` output, finds the next run of a schedule, and describes a schedule in English.
- `Sources/Cadence`: The SwiftUI app. `AppModel` holds the state, and `System/` runs the command-line tools.
- `Tests/CadenceCoreTests`: The unit tests for the core.

Launch arguments open a screen without clicks, for screenshots:

| Argument              | Result                                                                                                  |
| --------------------- | ------------------------------------------------------------------------------------------------------- |
| `-section <name>`     | Shows a section: `upNext`, `attention`, `agents`, `cron`, `scripts`, `loginItems`, `global` or `apple`. |
| `-select <label>`     | Selects a launchd job. Add `-edit YES` to open the editor, or `-tab Log` to show the log.               |
| `-script <file>`      | Selects a script. Add `-run YES` to run it.                                                             |
| `-new job`            | Opens a new-item sheet. Use `job`, `cron` or `script`.                                                  |
| `-notifyOnFailure NO` | Turns off notifications for this launch.                                                                |

For example: `open -n build/Cadence.app --args -select com.example.job -tab Log`.

## Share the app

`make app` signs the app with an ad-hoc signature. Other Macs block an app with an ad-hoc signature. To share the app, sign it with a Developer ID certificate and notarize it:

```sh
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" UNIVERSAL=1 make app
```

Then send the app to Apple with `xcrun notarytool submit` and staple the ticket with `xcrun stapler staple`.
