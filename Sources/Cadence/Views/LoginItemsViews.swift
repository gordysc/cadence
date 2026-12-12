import AppKit
import CadenceCore
import SwiftUI

extension AppModel {
    /// Finds a login item by its record UUID.
    ///
    /// - Parameter id: The UUID.
    /// - Returns: The item, or `nil`.
    func loginItem(id: String) -> BackgroundItem? {
        guard let loginItems else { return nil }
        return (loginItems.openAtLogin + loginItems.background.flatMap(\.items)).first { $0.id == id }
    }

    /// The app that owns a login item, if BTM knows it.
    ///
    /// - Parameter item: The item.
    /// - Returns: The owning app's record.
    func owner(of item: BackgroundItem) -> BackgroundItem? {
        loginItems?.background.first { $0.items.contains(item) }?.app
    }

    /// Opens System Settings › General › Login Items.
    func openLoginItemsSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
    }
}

/// Login items, in System Settings' two groups.
struct LoginItemsListView: View {
    /// The app model.
    @Bindable var model: AppModel

    /// The list, or a loading spinner.
    var body: some View {
        // `if let` unwraps the loaded items; until then, show progress.
        if let items = model.loginItems {
            List(selection: $model.selection) {
                Section("Open at Login") {
                    ForEach(model.filtered(items.openAtLogin) { $0.name }) { item in
                        LoginItemRow(item: item, icon: appIcon(item))
                            .tag(Selection.loginItem(item.id))
                    }
                }
                Section("Allowed in the Background") {
                    ForEach(model.filtered(items.background) { $0.name }) { group in
                        ForEach(group.items) { item in
                            LoginItemRow(item: item, icon: group.app.flatMap(appIcon), owner: group.app?.name)
                                .tag(Selection.loginItem(item.id))
                        }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack {
                    Text("Change these in System Settings.")
                    Spacer()
                    Button("Open Login Items…") { model.openLoginItemsSettings() }
                        .buttonStyle(.link)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.bar)
            }
        } else {
            ProgressView("Reading login items…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The icon of an app record.
    ///
    /// - Parameter item: An app's record.
    /// - Returns: Its icon, if the app is on disk.
    private func appIcon(_ item: BackgroundItem) -> NSImage? {
        item.url.flatMap(IconCache.icon(forApp:))
    }
}

/// One login item.
struct LoginItemRow: View {
    /// The item.
    var item: BackgroundItem
    /// Its app's icon.
    var icon: NSImage?
    /// The owning app's name, when different from the item's.
    var owner: String?

    /// The row.
    var body: some View {
        HStack(spacing: 10) {
            if let icon {
                Image(nsImage: icon).resizable().frame(width: 28, height: 28)
            } else {
                SymbolTile(symbol: item.kind == .daemon ? "gearshape.2" : "gearshape", tint: .indigo, size: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1)
                Text([owner == item.name ? nil : owner, kindText(item.kind)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if !item.isEnabled {
                Text("Off")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .opacity(item.isEnabled ? 1 : 0.6)
    }
}

/// Describes a login item's kind.
///
/// - Parameter kind: The kind.
/// - Returns: Short text.
func kindText(_ kind: BackgroundItem.Kind) -> String {
    switch kind {
    case .app: "App"
    case .loginItem: "Login item"
    case .agent: "Agent"
    case .daemon: "Daemon"
    case .other(let name): name.capitalized
    }
}

/// One login item's details.
struct LoginItemDetailView: View {
    /// The app model.
    var model: AppModel
    /// The item.
    var item: BackgroundItem

    /// The header and form.
    var body: some View {
        let owner = model.owner(of: item)
        // A matching launchd plist, for agents, to link to Cadence's own view.
        let job = model.allJobs.first { job in
            item.url.map { URL(filePath: $0).lastPathComponent == job.url.lastPathComponent } ?? false
        }
        VStack(spacing: 0) {
            DetailHeader(title: item.name, subtitle: nil) {
                if let icon = (item.kind == .app ? item : owner)?.url.flatMap(IconCache.icon(forApp:)) {
                    Image(nsImage: icon).resizable().frame(width: 52, height: 52)
                } else {
                    SymbolTile(symbol: "gearshape", tint: .indigo, size: 52)
                }
            } info: {
                Text(item.isEnabled ? "On" : "Off")
                    .fontWeight(.medium)
                    .foregroundStyle(item.isEnabled ? .green : .secondary)
                Text(kindText(item.kind)).foregroundStyle(.secondary)
            } actions: {
                Button("Open Login Items Settings…") { model.openLoginItemsSettings() }
            }
            Divider()
            Form {
                Section {
                    InfoRow(label: "Kind") { Text(kindText(item.kind)) }
                    if let owner, owner.name != item.name {
                        InfoRow(label: "Belongs to") { Text(owner.name) }
                    }
                    if let developer = item.developer {
                        InfoRow(label: "Developer") { Text(developer) }
                    }
                    if let bundle = item.bundleIdentifier {
                        InfoRow(label: "Bundle ID") { Text(bundle).font(.callout.monospaced()) }
                    }
                    if let path = item.executablePath {
                        PathRow(label: "Program", path: path, model: model)
                    }
                    if let url = item.url, url.hasPrefix("/") {
                        PathRow(label: item.kind == .app ? "App" : "File", path: url, model: model)
                    }
                }
                if let job {
                    Section {
                        Button("Show Launch Job in Cadence") {
                            model.section = job.domain == .userAgent ? .agents : .global
                            // The section change clears the selection, so set it after.
                            Task { model.selection = .job(job.id) }
                        }
                    }
                }
                Section {
                    Text("macOS manages login items. Turn them on or off in System Settings › General › Login Items & Extensions.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
    }
}
