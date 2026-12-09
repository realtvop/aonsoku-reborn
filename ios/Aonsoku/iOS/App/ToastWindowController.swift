import AonsokuKit
import UIKit

/// The app's toasts: a glass capsule under the status bar, in a window of
/// its own above sheets and Now Playing. The window shows only while a toast
/// is up, so it never affects the status bar or rotation the rest of the
/// time, and lets every touch through.
@MainActor
final class ToastWindowController {
    private let context: AppContext
    private let window: PassthroughWindow
    private let container = UIViewController()
    private var shown: (id: UUID, view: ToastCapsuleView)?
    private var hideTask: Task<Void, Never>?
    private var token: ObservationToken?

    private static let spring = (duration: 0.4, bounce: 0.25)

    init(scene: UIWindowScene, context: AppContext) {
        self.context = context
        window = PassthroughWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        container.view.backgroundColor = .clear
        window.rootViewController = container
        window.isUserInteractionEnabled = false
        window.isHidden = true
        ThemeRuntime.shared.apply(to: window)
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
        shown = (toast.id, view)
        insert(view)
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

    private func insert(_ view: ToastCapsuleView) {
        let root = container.view!
        view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(view)
        let maxWidth = view.widthAnchor.constraint(lessThanOrEqualToConstant: 520)
        let fill = view.widthAnchor.constraint(equalTo: root.widthAnchor)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 8),
            view.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            maxWidth, fill,
        ])
        root.layoutIfNeeded()
        // Moves in from above the top edge as it fades in.
        view.transform = CGAffineTransform(translationX: 0, y: -view.frame.maxY)
        view.alpha = 0
        animate {
            view.transform = .identity
            view.alpha = 1
        }
    }

    private func remove(_ view: ToastCapsuleView) {
        animate {
            view.alpha = 0
            view.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
        } completion: {
            view.removeFromSuperview()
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
