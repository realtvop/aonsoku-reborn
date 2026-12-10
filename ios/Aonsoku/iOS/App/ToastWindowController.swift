import AonsokuKit
import ObjectiveC
import UIKit

/// Where a scene's toasts rest: 12 points above the collapsed player (the
/// mini player, the iPad bar or the mini player above the tab bar before
/// iOS 26), or above the open player's progress bar. The player container
/// keeps it current as the bar moves, minimizes and rotates.
@MainActor
final class ToastPlacement {
    /// The window y a toast's bottom edge stays 12 points above; nil puts
    /// toasts above the bottom safe area and the tab bar.
    var limit: CGFloat? {
        didSet { if limit != oldValue { onChange?() } }
    }

    fileprivate var onChange: (() -> Void)?
}

private nonisolated(unsafe) var toastPlacementKey: UInt8 = 0

extension UIWindowScene {
    /// The scene's toast placement, shared by its player and toast window.
    @MainActor var toastPlacement: ToastPlacement {
        if let placement = objc_getAssociatedObject(self, &toastPlacementKey) as? ToastPlacement {
            return placement
        }
        let placement = ToastPlacement()
        objc_setAssociatedObject(self, &toastPlacementKey, placement, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return placement
    }
}

/// The app's toasts: a glass capsule centered above the player at the
/// bottom, in a window of its own above sheets and Now Playing. The window
/// shows only while a toast is up, so it never affects the status bar or
/// rotation the rest of the time, and lets every touch through.
@MainActor
final class ToastWindowController {
    private let context: AppContext
    private let window: PassthroughWindow
    private let container = ToastContainerController()
    private let placement: ToastPlacement
    private var shown: (id: UUID, view: ToastCapsuleView, bottom: NSLayoutConstraint)?
    private var hideTask: Task<Void, Never>?
    private var token: ObservationToken?

    private static let spring = (duration: 0.4, bounce: 0.25)
    private static let gap: CGFloat = 12
    /// The tab bar's height when no player marks the bottom.
    private static let tabBarHeight: CGFloat = 49

    init(scene: UIWindowScene, context: AppContext) {
        self.context = context
        placement = scene.toastPlacement
        window = PassthroughWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        container.view.backgroundColor = .clear
        window.rootViewController = container
        window.isUserInteractionEnabled = false
        window.isHidden = true
        ThemeRuntime.shared.apply(to: window)
        placement.onChange = { [weak self] in self?.followPlacement() }
        container.onLayout = { [weak self] in self?.followPlacement() }
        token = observe { [weak self] in self?.follow() }
    }

    private func follow() {
        let toast = context.toasts.current
        let text = toast.map(text(of:))
        guard toast?.id != shown?.id else {
            if let text, let shown { shown.view.update(text: text) }
            return
        }
        if let previous = shown?.view { remove(previous) }
        shown = nil
        hideTask?.cancel()
        guard let toast, let text else {
            // Leaves time for the toast's exit animation.
            hideTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                self?.window.isHidden = true
            }
            return
        }
        window.isHidden = false
        let view = ToastCapsuleView(toast: toast, text: text)
        let bottom = insert(view)
        shown = (toast.id, view, bottom)
        switch toast.style {
        case .success: context.haptic(.success)
        case .error: context.haptic(.error)
        case .info: break
        }
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    private func text(of toast: Toast) -> String {
        switch toast.message {
        case let .key(key, args): context.t(key, args)
        case let .text(text): text
        }
    }

    /// The y of the toast's bottom edge in the toast window.
    private func bottomEdge() -> CGFloat {
        let root = container.view!
        if let limit = placement.limit {
            return limit - Self.gap
        }
        let isCompact = root.traitCollection.horizontalSizeClass != .regular
        return root.bounds.maxY - root.safeAreaInsets.bottom - (isCompact ? Self.tabBarHeight : 0) - Self.gap
    }

    private func insert(_ view: ToastCapsuleView) -> NSLayoutConstraint {
        let root = container.view!
        view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(view)
        let maxWidth = view.widthAnchor.constraint(lessThanOrEqualToConstant: 520)
        let fill = view.widthAnchor.constraint(equalTo: root.widthAnchor)
        fill.priority = .defaultHigh
        let bottom = view.bottomAnchor.constraint(equalTo: root.topAnchor, constant: bottomEdge())
        NSLayoutConstraint.activate([
            bottom,
            view.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            maxWidth, fill,
        ])
        root.layoutIfNeeded()
        // Moves in from below the bottom edge as it fades in.
        view.alpha = 0
        if !UIAccessibility.isReduceMotionEnabled {
            view.transform = CGAffineTransform(translationX: 0, y: root.bounds.maxY - view.frame.minY)
        }
        animate {
            view.transform = .identity
            view.alpha = 1
        }
        return bottom
    }

    private func remove(_ view: ToastCapsuleView) {
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        animate {
            view.alpha = 0
            // Leaves downward, toward the player it came from.
            if !reduceMotion {
                view.transform = CGAffineTransform(translationX: 0, y: view.bounds.height + Self.gap)
            }
        } completion: {
            view.removeFromSuperview()
        }
    }

    /// Follows the player: small steps (the bar minimizing, a sidebar
    /// pushing it) at once, a jump (the player opening) with the toast's
    /// spring.
    private func followPlacement() {
        guard let shown else { return }
        let edge = bottomEdge()
        let distance = abs(shown.bottom.constant - edge)
        guard distance > 0.5 else { return }
        shown.bottom.constant = edge
        let root = container.view!
        if distance > 24, !UIAccessibility.isReduceMotionEnabled {
            animate { root.layoutIfNeeded() }
        } else {
            root.layoutIfNeeded()
        }
    }

    private func animate(_ animations: @escaping () -> Void, completion: (() -> Void)? = nil) {
        if #available(iOS 17, *) {
            UIView.animate(springDuration: Self.spring.duration, bounce: Self.spring.bounce) {
                animations()
            } completion: { _ in
                completion?()
            }
        } else {
            UIView.animate(
                withDuration: Self.spring.duration, delay: 0, usingSpringWithDamping: 0.75,
                initialSpringVelocity: 0, animations: animations
            ) { _ in
                completion?()
            }
        }
    }
}

/// The toast window's root, which reports its layout so a toast keeps its
/// place across rotation.
private final class ToastContainerController: UIViewController {
    var onLayout: (() -> Void)?

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        onLayout?()
    }
}

/// A window that lets every touch through to the app below.
private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }
}

/// The toast: its symbol and text on a glass capsule, inset 24pt from the
/// window's sides and at most 520pt wide with them.
private final class ToastCapsuleView: UIView {
    private let glass: UIVisualEffectView
    private let label = UILabel()

    init(toast: Toast, text: String) {
        if #available(iOS 26, *) {
            let effect = UIGlassEffect()
            glass = UIVisualEffectView(effect: effect)
            glass.cornerConfiguration = .capsule()
        } else {
            glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
            glass.clipsToBounds = true
        }
        super.init(frame: .zero)
        isUserInteractionEnabled = false

        let symbolFont = UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .semibold))
        let symbol = UIImageView(image: UIImage(
            systemName: Self.symbol(for: toast),
            withConfiguration: UIImage.SymbolConfiguration(font: symbolFont)
        ))
        symbol.tintColor = switch toast.style {
        case .success: .theme(.primary)
        case .error: .systemRed
        case .info: .secondaryLabel
        }
        symbol.setContentHuggingPriority(.required, for: .horizontal)
        symbol.setContentCompressionResistancePriority(.required, for: .horizontal)

        label.text = text
        label.font = UIFontMetrics(forTextStyle: .subheadline).scaledFont(
            for: .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .semibold)
        )
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 2
        label.textAlignment = .natural
        label.textColor = .label

        let row = UIStackView(arrangedSubviews: [symbol, label])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        glass.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(row)
        addSubview(glass)
        // The capsule hugs its content, centered in the inset width.
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: 18),
            row.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -18),
            row.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: 12),
            row.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -12),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.centerXAnchor.constraint(equalTo: centerXAnchor),
            glass.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            glass.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(text: String) {
        label.text = text
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if #unavailable(iOS 26) {
            glass.layer.cornerRadius = glass.bounds.height / 2
            glass.layer.cornerCurve = .continuous
        }
    }

    private static func symbol(for toast: Toast) -> String {
        if let systemImage = toast.systemImage { return systemImage }
        return switch toast.style {
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        case .info: "info.circle.fill"
        }
    }
}
