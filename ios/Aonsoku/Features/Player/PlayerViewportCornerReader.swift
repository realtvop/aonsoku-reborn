import SwiftUI
import UIKit

struct PlayerWindowGeometry: Equatable {
    let size: CGSize
    let insets: EdgeInsets
    let orientation: UIInterfaceOrientation
}

/// A stationary, full-viewport probe, so dragging the player cannot change
/// its baseline. UIKit resolves screen/window corners without device tables
/// or private display properties, and invalidates layout when they change.
struct PlayerViewportCornerReader: UIViewRepresentable {
    var onChange: (CGFloat) -> Void
    var onWindowGeometryChange: (PlayerWindowGeometry) -> Void

    func makeUIView(context: Context) -> CornerView {
        CornerView(onChange: onChange, onWindowGeometryChange: onWindowGeometryChange)
    }

    func updateUIView(_ view: CornerView, context: Context) {
        view.onChange = onChange
        view.onWindowGeometryChange = onWindowGeometryChange
        view.reportWindowGeometry()
    }

    final class CornerView: UIView {
        var onChange: (CGFloat) -> Void
        var onWindowGeometryChange: (PlayerWindowGeometry) -> Void
        private var lastRadius: CGFloat?
        private var lastWindowGeometry: PlayerWindowGeometry?

        init(
            onChange: @escaping (CGFloat) -> Void,
            onWindowGeometryChange: @escaping (PlayerWindowGeometry) -> Void
        ) {
            self.onChange = onChange
            self.onWindowGeometryChange = onWindowGeometryChange
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            if #available(iOS 26, *) {
                cornerConfiguration = .uniformCorners(radius: .containerConcentric())
            }
            if AppDevice.isPad {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(sceneDidActivate(_:)), name: UIScene.didActivateNotification, object: nil
                )
            }
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            reportWindowGeometry()
            guard window != nil, !bounds.isEmpty else { return }
            let radius: CGFloat
            if #available(iOS 26, *) { radius = effectiveRadius(corner: .allCorners) }
            else { radius = 0 } // Older systems use the existing 0...32pt dismissal mask.
            guard radius != lastRadius else { return }
            lastRadius = radius
            // Do not mutate SwiftUI state from UIKit's layout pass.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.lastRadius == radius else { return }
                self.onChange(radius)
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            reportWindowGeometry()
        }

        @objc private func sceneDidActivate(_ notification: Notification) {
            guard let scene = window?.windowScene, notification.object as? UIScene === scene else { return }
            reportWindowGeometry()
        }

        func reportWindowGeometry() {
            guard AppDevice.isPad, let window, let scene = window.windowScene, !window.bounds.isEmpty,
                  lastWindowGeometry == nil || scene.activationState == .foregroundActive else { return }
            let insets = window.safeAreaInsets
            let isRightToLeft = window.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let geometry = PlayerWindowGeometry(
                size: window.bounds.size,
                insets: EdgeInsets(
                    top: insets.top, leading: isRightToLeft ? insets.right : insets.left,
                    bottom: insets.bottom, trailing: isRightToLeft ? insets.left : insets.right
                ),
                orientation: scene.effectiveGeometry.interfaceOrientation
            )
            guard geometry != lastWindowGeometry else { return }
            lastWindowGeometry = geometry
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, self.lastWindowGeometry == geometry else { return }
                self.onWindowGeometryChange(geometry)
            }
        }
    }
}
