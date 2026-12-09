import AonsokuKit
import AppKit

/// The account at the bottom of the sidebar, as on the iPad. Its menu says
/// who is signed in where, whether the server answers and how the library
/// sync stands, with Sync Now, Settings and Sign Out. The server is pinged
/// when the menu opens and when the account or the connection changes, as
/// the iOS account sheet does.
final class MacAccountBar: NSView, NSMenuDelegate {
    private let context: AppContext
    private let button = NSButton(title: "", target: nil, action: nil)
    private let avatar = MacAvatarView()
    private let name = NSTextField(labelWithString: "")
    private let accountMenu = NSMenu()
    private var avatarTask: Task<Void, Never>?
    private var avatarUsername: String?
    private var pingIdentity: PingIdentity?
    private var items: Items?

    private struct PingIdentity: Equatable {
        let account: ServerAccount?
        let isOnline: Bool
    }

    /// The menu's items that follow the stores while it is open.
    private struct Items {
        let header: NSMenuItem
        let server: NSMenuItem
        let connection: NSMenuItem
        let sync: NSMenuItem
        let syncNow: NSMenuItem
        let cancelSync: NSMenuItem
        let refresh: NSMenuItem
        let settings: NSMenuItem
        let signOut: NSMenuItem
    }

    init(context: AppContext) {
        self.context = context
        super.init(frame: .zero)
        button.isBordered = false
        button.title = ""
        button.target = self
        button.action = #selector(showMenu)
        button.translatesAutoresizingMaskIntoConstraints = false
        avatar.translatesAutoresizingMaskIntoConstraints = false
        name.translatesAutoresizingMaskIntoConstraints = false
        name.font = .text(.body)
        name.textColor = .labelColor
        name.lineBreakMode = .byTruncatingTail
        avatar.setAccessibilityElement(false)
        name.setAccessibilityElement(false)
        addSubview(button)
        addSubview(avatar)
        addSubview(name)
        let side = Layout.sidebarArtworkSize
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            button.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            button.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            button.heightAnchor.constraint(equalToConstant: side + 16),
            avatar.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 8),
            avatar.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            avatar.widthAnchor.constraint(equalToConstant: side),
            avatar.heightAnchor.constraint(equalToConstant: side),
            name.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 6),
            name.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: -8),
            name.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ])
        accountMenu.delegate = self
        accountMenu.autoenablesItems = false
        buildMenu()

        let session = context.session
        let network = context.network
        observe { [weak self] in
            guard let self else { return }
            let username = session.account?.username ?? ""
            self.name.stringValue = username
            self.avatar.initial = username.prefix(1).uppercased()
            self.loadAvatar(username)
            let summary = self.summary
            self.button.toolTip = summary
            self.button.setAccessibilityLabel(self.context.t("native.mac.account.menu"))
            self.button.setAccessibilityValue(summary)
            self.updateItems()
        }
        observe { [weak self] in
            let identity = PingIdentity(account: session.account, isOnline: network.isOnline)
            DispatchQueue.main.async { [weak self] in
                guard let self, identity != self.pingIdentity else { return }
                self.pingIdentity = identity
                self.ping()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Menu

    private func buildMenu() {
        func item(_ action: Selector?) -> NSMenuItem {
            let item = NSMenuItem(title: "", action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        let items = Items(
            header: NSMenuItem.sectionHeader(title: ""),
            server: item(nil),
            connection: item(nil),
            sync: item(nil),
            syncNow: item(#selector(syncNow)),
            cancelSync: item(#selector(cancelSync)),
            refresh: item(#selector(refresh)),
            settings: item(#selector(openSettings)),
            signOut: item(#selector(confirmSignOut))
        )
        for info in [items.server, items.connection, items.sync] {
            info.isEnabled = false
        }
        accountMenu.items = [
            items.header, items.server, items.connection, items.sync,
            .separator(), items.syncNow, items.cancelSync, items.refresh,
            .separator(), items.settings, items.signOut,
        ]
        self.items = items
    }

    /// Reads what the menu shows, so the observer that calls it follows it.
    private func updateItems() {
        guard let items else { return }
        let t = context.t
        let sync = context.sync
        let isOnline = context.network.isOnline
        items.header.title = context.session.account?.username ?? ""
        items.server.title = serverLine
        items.connection.title = connectionText
        if let text = SyncPhaseText.text(sync.phase, t, operation: sync.operation) {
            items.sync.title = text
            items.sync.isHidden = false
        } else if let lastSyncedAt = sync.lastSyncedAt {
            items.sync.title = "\(t("settings.storage.sync.lastSynced")): \(Formatters.relative(lastSyncedAt, locale: t.locale))"
            items.sync.isHidden = false
        } else {
            items.sync.isHidden = true
        }
        items.syncNow.title = t("settings.storage.sync.syncNow")
        items.syncNow.isEnabled = !sync.isSyncing && isOnline
        items.cancelSync.title = t("settings.storage.sync.cancel")
        items.cancelSync.isHidden = !sync.isSyncing
        items.refresh.title = t("native.mac.account.refreshStatus")
        items.refresh.isEnabled = isOnline
        items.settings.title = t("native.mac.menu.settings")
        items.signOut.title = t("native.mac.account.signOut")
    }

    @objc private func showMenu() {
        // Upward from the bar, which is at the bottom of the window.
        let last = accountMenu.items.last { !$0.isHidden && !$0.isSeparatorItem }
        accountMenu.popUp(positioning: last, at: NSPoint(x: button.frame.minX, y: button.frame.maxY + 4), in: self)
    }

    func menuWillOpen(_ menu: NSMenu) {
        ping()
    }

    private func ping() {
        let session = context.session
        guard peek({ context.network.isOnline }) else { return }
        Task { await session.checkServerConnection() }
    }

    @objc private func syncNow() { context.sync.syncNow() }
    @objc private func cancelSync() { context.sync.cancel() }
    @objc private func refresh() { ping() }
    @objc private func openSettings() { context.router.openSettings() }

    @objc private func confirmSignOut() {
        guard let window else { return }
        let t = context.t
        let alert = NSAlert()
        alert.messageText = t("logout.dialog.title")
        alert.informativeText = t("logout.dialog.description")
        let confirm = alert.addButton(withTitle: t("logout.dialog.confirm"))
        confirm.hasDestructiveAction = true
        alert.addButton(withTitle: t("logout.dialog.cancel")).keyEquivalent = "\u{1b}"
        let app = context.app
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated { app.signOut() }
        }
    }

    // MARK: Text

    private var serverLine: String {
        guard let account = context.session.account else { return "" }
        let host = URL(string: account.activeUrl)?.host() ?? account.activeUrl
        return account.serverType.isEmpty ? host : "\(host) · \(account.serverType.capitalized)"
    }

    private var connectionText: String {
        let t = context.t
        if !context.network.isOnline { return t("offline.mode") }
        return switch context.session.serverConnection {
        case .unchecked: t("native.serverConnection.unchecked")
        case .checking: t("native.serverConnection.checking")
        case .available: t("native.serverConnection.available")
        case let .failed(message): "\(t("native.serverConnection.failed")): \(message)"
        }
    }

    private var summary: String {
        [context.session.account?.username, serverLine, connectionText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    // MARK: Avatar

    private func loadAvatar(_ username: String) {
        guard username != avatarUsername else { return }
        avatarUsername = username
        avatarTask?.cancel()
        avatar.image = nil
        guard !username.isEmpty else { return }
        let loader = ArtworkLoader(artwork: context.artwork)
        avatarTask = Task { [weak self] in
            let image = await loader.avatar(username: username)
            guard !Task.isCancelled else { return }
            self?.avatar.image = image
        }
    }
}

/// The user's avatar, or their initial on the accent color.
private final class MacAvatarView: NSView {
    var image: NSImage? {
        didSet { updateContent() }
    }

    var initial = "" {
        didSet { label.stringValue = initial }
    }

    private let imageView = NSImageView()
    private let label = NSTextField(labelWithString: "")

    override var wantsUpdateLayer: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.textColor = .white
        label.alignment = .center
        addSubview(imageView)
        addSubview(label)
        NSLayoutConstraint.activate([
            imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
            imageView.topAnchor.constraint(equalTo: topAnchor),
            imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        updateContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        let base = NSFont.systemFont(ofSize: bounds.height * 0.45, weight: .semibold)
        let rounded = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 0) }
        label.font = rounded ?? base
    }

    override func updateLayer() {
        var color: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            color = NSColor.controlAccentColor.cgColor
        }
        layer?.backgroundColor = color
    }

    private func updateContent() {
        imageView.image = image
        imageView.isHidden = image == nil
        label.isHidden = image != nil
    }
}
