import AonsokuKit
import AppKit

/// The app's toasts: a click-through panel over the top edge of the window
/// in front, one level up so the toast stays above sheets too, which AppKit
/// draws as windows of their own. The panel follows the window instead of
/// being its child, since a child window is kept at its parent's level, and
/// like other panels it hides while the app is in the background.
@MainActor
final class MacToastPresenter: NSObject {
    private static let size = NSSize(width: 560, height: 120)

    private let context: AppContext
    private let panel: NSPanel
    private let container = MacToastContainer()
    private weak var followed: NSWindow?
    private var hideTask: Task<Void, Never>?
    private var shownID: UUID?

    init(context: AppContext) {
        self.context = context
        panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.level = .floating
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.contentView = container
        ThemeRuntime.shared.apply(to: panel)
        let center = NotificationCenter.default
        for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
            center.addObserver(self, selector: #selector(windowMoved(_:)), name: name, object: nil)
        }
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification] {
            center.addObserver(self, selector: #selector(windowLeft(_:)), name: name, object: nil)
        }
        let toasts = context.toasts
        let t = context.t
        observe { [weak self] in
            let toast = toasts.current
            let text = toast.map { Self.text(of: $0, t) }
            self?.show(toast, text: text)
        }
    }

    private static func text(of toast: Toast, _ t: Localizer) -> String {
        switch toast.message {
        case let .key(key, args): t(key, args)
        case let .text(text): text
        }
    }

    // MARK: Showing

    private func show(_ toast: Toast?, text: String?) {
        guard toast?.id != shownID else { return }
        shownID = toast?.id
        hideTask?.cancel()
        container.removeToast()
        guard let toast, let text else {
            // Leaves time for the toast's exit animation.
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                self?.panel.orderOut(nil)
            }
            return
        }
        if let window = targetWindow, window.isVisible, !window.isMiniaturized {
            followed = window
            position()
            panel.orderFront(nil)
        }
        container.insert(MacToastCapsule(toast: toast, text: text))
        switch toast.style {
        case .success: context.haptic(.success)
        case .error: context.haptic(.error)
        case .info: break
        }
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: text,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    /// The key window, or the window a key sheet belongs to; the main
    /// window while another app is in front.
    private var targetWindow: NSWindow? {
        if let key = NSApp.keyWindow, !(key is NSPanel) {
            return key.sheetParent ?? key
        }
        return MacAppDelegate.shared.mainWindow
    }

    /// Centered under the title bar and toolbar.
    private func position() {
        guard let window = followed else { return }
        let frame = window.frame
        let contentTop = window.contentLayoutRect.maxY
        let width = min(Self.size.width, frame.width)
        panel.setFrame(
            NSRect(
                x: frame.minX + (frame.width - width) / 2,
                y: frame.minY + contentTop - Self.size.height,
                width: width,
                height: Self.size.height
            ),
            display: false
        )
    }

    @objc private func windowMoved(_ notification: Notification) {
        guard notification.object as? NSWindow === followed else { return }
        position()
    }

    @objc private func windowLeft(_ notification: Notification) {
        guard notification.object as? NSWindow === followed else { return }
        panel.orderOut(nil)
    }
}

/// The panel's content: the capsules, which come in from the top and leave
/// fading and shrinking.
private final class MacToastContainer: NSView {
    private var current: MacToastCapsule?

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func insert(_ capsule: MacToastCapsule) {
        current = capsule
        addSubview(capsule)
        let size = capsule.fittingSize(maxWidth: min(472, bounds.width - 48))
        let final = NSRect(x: (bounds.width - size.width) / 2, y: 8, width: size.width, height: size.height)
        capsule.autoresizingMask = [.minXMargin, .maxXMargin]
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        capsule.frame = reduceMotion ? final : final.offsetBy(dx: 0, dy: -(final.maxY))
        capsule.alphaValue = 0
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = 0.4
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.05)
            capsule.animator().frame = final
            capsule.animator().alphaValue = 1
        }
    }

    func removeToast() {
        guard let capsule = current else { return }
        current = nil
        capsule.wantsLayer = true
        if let layer = capsule.layer {
            let bounds = layer.bounds
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.position = CGPoint(x: capsule.frame.midX, y: capsule.frame.midY)
            layer.bounds = bounds
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1
            scale.toValue = 0.9
            scale.duration = 0.3
            scale.fillMode = .forwards
            scale.isRemovedOnCompletion = false
            layer.add(scale, forKey: "scale")
        }
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = 0.3
            capsule.animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated { capsule.removeFromSuperview() }
        }
    }
}

/// One toast: the style's symbol and the text, at most two lines, on glass.
private final class MacToastCapsule: NSView {
    private let symbol = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private let background: NSView

    init(toast: Toast, text: String) {
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            background = glass
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .behindWindow
            material.state = .active
            background = material
        }
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(background)

        let fallback = switch toast.style {
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
        let name = toast.systemImage ?? fallback
        let body = NSFont.preferredFont(forTextStyle: .body)
        symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: body.pointSize, weight: .semibold))
        symbol.contentTintColor = switch toast.style {
        case .success: .theme(.primary)
        case .error: .systemRed
        case .info: .secondaryLabelColor
        }
        symbol.setAccessibilityElement(false)

        let subheadline = NSFont.preferredFont(forTextStyle: .subheadline)
        label.font = NSFont.systemFont(ofSize: subheadline.pointSize, weight: .semibold)
        label.stringValue = text
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .labelColor
        label.isSelectable = false

        let stack = NSStackView(views: [symbol, label])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 18, bottom: 12, right: 18)
        if #available(macOS 26, *), let glass = background as? NSGlassEffectView {
            glass.contentView = stack
        } else {
            background.addSubview(stack)
            stack.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
                stack.topAnchor.constraint(equalTo: background.topAnchor),
                stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            ])
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    /// The capsule's size for its text, no wider than `maxWidth`.
    func fittingSize(maxWidth: CGFloat) -> NSSize {
        let symbolWidth = symbol.intrinsicContentSize.width
        let horizontal: CGFloat = 18 * 2 + 10 + symbolWidth
        label.preferredMaxLayoutWidth = max(maxWidth - horizontal, 40)
        let textSize = label.intrinsicContentSize
        let height = max(textSize.height, symbol.intrinsicContentSize.height) + 24
        return NSSize(width: min(ceil(textSize.width + horizontal), maxWidth), height: ceil(height))
    }

    override func layout() {
        super.layout()
        background.frame = bounds
        let radius = bounds.height / 2
        if #available(macOS 26, *), let glass = background as? NSGlassEffectView {
            glass.cornerRadius = radius
        } else {
            background.wantsLayer = true
            background.layer?.cornerRadius = radius
            background.layer?.masksToBounds = true
        }
    }
}
