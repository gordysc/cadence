import AppKit
import CadenceCore
import SwiftUI

/// A centred placeholder for empty lists and empty selections.
struct EmptyState: View {
    /// The SF Symbol.
    var symbol: String
    /// The headline.
    var title: String
    /// The explanation.
    var message: String
    /// An optional button: its title and what it does.
    var action: (String, () -> Void)?

    /// The placeholder.
    var body: some View {
        // `ContentUnavailableView` is the system's standard empty state, with
        // the right fonts and spacing for the platform.
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(message)
        } actions: {
            // `if let` unwraps the optional tuple; with no action, no button.
            if let action {
                Button(action.0, action: action.1)
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}

/// The colour for a job state.
///
/// - Parameter state: The state.
/// - Returns: Green running, red failed, and so on.
func stateColor(_ state: JobState) -> Color {
    switch state {
    case .running: .green
    case .idle: .blue
    case .failed: .red
    case .disabled, .notLoaded: .secondary
    }
}

/// A small coloured dot for a job's state, for list rows.
struct StateDot: View {
    /// The state.
    var state: JobState

    /// The dot, pulsing gently while the job runs. A job launchd hasn't
    /// loaded gets a hollow ring: nothing is wrong, it just isn't active.
    var body: some View {
        Circle()
            .fill(state == .notLoaded ? Color.clear : stateColor(state))
            .strokeBorder(state == .notLoaded ? Color.secondary : Color.clear, lineWidth: 1.5)
            .frame(width: 8, height: 8)
            .overlay {
                if case .running = state {
                    // `.symbolEffect` can't animate a shape, so a repeating
                    // phase animator draws the pulse ring instead.
                    PhaseAnimator([false, true]) { expanded in
                        Circle()
                            .stroke(Color.green.opacity(expanded ? 0 : 0.6), lineWidth: 2)
                            .scaleEffect(expanded ? 2.4 : 1)
                    } animation: { _ in .easeOut(duration: 1.2) }
                }
            }
            .help(state.title)
    }
}

/// A capsule with the state's name, for headers.
struct StateBadge: View {
    /// The state.
    var state: JobState

    /// The badge.
    var body: some View {
        HStack(spacing: 5) {
            StateDot(state: state)
            Text(text)
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(stateColor(state).opacity(0.12), in: Capsule())
        .foregroundStyle(stateColor(state) == .secondary ? Color.secondary : stateColor(state))
    }

    /// The label, with the PID or exit status where it helps.
    private var text: String {
        switch state {
        case .running(let pid): "Running · PID \(pid)"
        case .failed(let status): "Failed · \(LaunchctlOutput.describeExit(status))"
        default: state.title
        }
    }
}

/// The top of every detail pane: icon, title and facts, with the actions
/// on their own row underneath so long names never squeeze the buttons.
struct DetailHeader<Icon: View, Info: View, Actions: View>: View {
    /// The headline.
    var title: String
    /// A monospaced line under the title, such as a label or an expression.
    var subtitle: String?
    /// The large icon. `@ViewBuilder` lets callers pass views as a closure.
    @ViewBuilder var icon: Icon
    /// Badges and facts under the title.
    @ViewBuilder var info: Info
    /// The buttons.
    @ViewBuilder var actions: Actions

    /// The header.
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                icon
                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(title)
                    if let subtitle, subtitle != title {
                        Text(subtitle)
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                    HStack(spacing: 8) { info }
                        .font(.callout)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) { actions }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
}

/// The icon for a launchd job: its app's icon when it has one, otherwise a symbol.
struct JobIcon: View {
    /// The job.
    var job: LaunchJob
    /// The icon's side length.
    var size: CGFloat = 28

    /// The icon.
    var body: some View {
        if let image = IconCache.icon(for: job) {
            Image(nsImage: image)
                .resizable()
                .frame(width: size, height: size)
        } else {
            SymbolTile(symbol: symbol, tint: tint, size: size)
        }
    }

    /// A symbol for the kind of job.
    private var symbol: String {
        if job.shellCommand != nil { return "terminal" }
        if job.domain.isDaemon { return "gearshape.2" }
        return job.domain == .userAgent ? "person.crop.circle.badge.clock" : "gearshape"
    }

    /// The tile colour for the kind of job.
    private var tint: Color {
        switch job.domain {
        case .userAgent: .accentColor
        case .globalAgent, .globalDaemon: .indigo
        case .appleAgent, .appleDaemon: .gray
        }
    }
}

/// An SF Symbol on a rounded, tinted tile, like a small app icon.
struct SymbolTile: View {
    /// The symbol.
    var symbol: String
    /// The tile's colour.
    var tint: Color
    /// The tile's side length.
    var size: CGFloat

    /// The tile.
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.48, weight: .semibold))
                    .foregroundStyle(.white)
            }
    }
}

/// Looks up and remembers app icons, so scrolling a list doesn't hit the disk.
@MainActor
enum IconCache {
    /// Icons by app path. `NSImage?` so a miss is remembered too.
    private static var icons: [String: NSImage?] = [:]

    /// The icon of the app that owns a job, if one can be found.
    ///
    /// - Parameter job: The job.
    /// - Returns: The app's icon, or `nil`.
    static func icon(for job: LaunchJob) -> NSImage? {
        // Prefer the app the executable lives in; else an associated bundle ID.
        let app = job.enclosingApp ?? job.associatedBundleIdentifiers.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .first
        guard let app else { return nil }
        return icon(forApp: app.path)
    }

    /// The icon of an app bundle, or `nil` if it isn't on disk.
    ///
    /// - Parameter path: The `.app` path.
    /// - Returns: The icon.
    static func icon(forApp path: String) -> NSImage? {
        if let cached = icons[path] { return cached }
        let image = FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
        icons[path] = image
        return image
    }
}

/// A label and value side by side, for detail forms.
struct InfoRow<Value: View>: View {
    /// The label on the left.
    var label: String
    /// The value on the right.
    @ViewBuilder var value: Value

    /// The row.
    var body: some View {
        LabeledContent(label) {
            value
                .textSelection(.enabled)
                .multilineTextAlignment(.trailing)
        }
    }
}

/// A path with buttons to reveal it in Finder.
struct PathRow: View {
    /// The label.
    var label: String
    /// The path.
    var path: String
    /// The model, for revealing.
    var model: AppModel

    /// The row.
    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                Text(path)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Button {
                    model.reveal(path)
                } label: {
                    Image(systemName: "arrow.right.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Show in Finder")
                .disabled(!FileManager.default.fileExists(atPath: path))
            }
        }
    }
}

/// A command line shown as code, with a copy button.
struct CommandBlock: View {
    /// The text to show.
    var text: String

    /// The block.
    var body: some View {
        HStack(alignment: .top) {
            Text(text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy")
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Joins a command line into one shell-style string, quoting arguments with spaces.
///
/// - Parameter arguments: The executable and its arguments.
/// - Returns: Text you could paste into Terminal.
func shellLine(_ arguments: [String]) -> String {
    arguments.map { argument in
        let safe = argument.allSatisfy { $0.isLetter || $0.isNumber || "/._-=:,+@%".contains($0) }
        return safe && !argument.isEmpty ? argument : "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    .joined(separator: " ")
}

/// "in 5 min", "in 2 hr", "tomorrow at 9:00 AM" — short text for when something runs next.
///
/// - Parameters:
///   - date: The time.
///   - now: The current time.
/// - Returns: The text.
func nextRunText(_ date: Date, now: Date = .now) -> String {
    let seconds = date.timeIntervalSince(now)
    if seconds < 3_600 {
        return "in \(max(1, Int(seconds / 60))) min"
    }
    if Calendar.current.isDate(date, inSameDayAs: now) {
        return "today at " + date.formatted(date: .omitted, time: .shortened)
    }
    if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now),
       Calendar.current.isDate(date, inSameDayAs: tomorrow) {
        return "tomorrow at " + date.formatted(date: .omitted, time: .shortened)
    }
    return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
}

/// Program output in a monospaced, scrollable pane that follows new lines like `tail -f`.
///
/// Lines never wrap, so columns line up; the pane scrolls sideways instead.
/// It wraps AppKit's `NSTextView`, which handles hundreds of kilobytes of
/// text smoothly, where a SwiftUI `Text` would lay it all out on each update.
struct TerminalText: NSViewRepresentable {
    /// The output.
    var text: String
    /// What to show when there's no output.
    var placeholder: String

    /// Builds the scroll view and its text view once.
    ///
    /// - Parameter context: SwiftUI's context, unused.
    /// - Returns: The scroll view.
    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        // `as!` is safe: `scrollableTextView()` always holds an NSTextView.
        let textView = scrollView.documentView as! NSTextView
        textView.isEditable = false
        textView.isSelectable = true
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize - 1, weight: .regular)
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.backgroundColor = .textBackgroundColor
        // No wrapping: let the text container grow as wide as the longest line.
        textView.isHorizontallyResizable = true
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                       height: CGFloat.greatestFiniteMagnitude)
        return scrollView
    }

    /// Shows new text, and keeps following the end if you were already there.
    ///
    /// - Parameters:
    ///   - scrollView: The view from ``makeNSView(context:)``.
    ///   - context: SwiftUI's context, unused.
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let textView = scrollView.documentView as! NSTextView
        let shown = text.isEmpty ? placeholder : text
        guard textView.string != shown else { return }
        // Only follow new output if you haven't scrolled up to read something.
        let visible = scrollView.contentView.bounds
        let following = visible.maxY >= textView.bounds.maxY - 24
        textView.string = shown
        textView.textColor = text.isEmpty ? .secondaryLabelColor : .labelColor
        if following {
            // Scroll down only. `scrollToEndOfDocument` would also scroll
            // sideways to where the last line ends.
            if let container = textView.textContainer {
                textView.layoutManager?.ensureLayout(for: container)
            }
            let bottom = max(0, textView.frame.height - scrollView.contentView.bounds.height)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: bottom))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }
}
