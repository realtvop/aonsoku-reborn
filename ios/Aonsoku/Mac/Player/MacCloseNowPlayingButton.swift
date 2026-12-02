import AonsokuKit
import AppKit
import SwiftUI

/// A window-edge control that stays available when the native toolbar hides.
struct MacCloseNowPlayingButton: NSViewRepresentable {
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    func makeNSView(context: Context) -> WindowControlView {
        WindowControlView()
    }

    func updateNSView(_ view: WindowControlView, context: Context) {
        let label = t("native.mac.player.hideNowPlaying")
        view.button.setAccessibilityLabel(label)
        view.button.toolTip = label
        view.onClose = { router.isNowPlayingPresented = false }
        view.needsLayout = true
    }

    final class WindowControlView: NSView {
        let button = NSButton()
        var onClose: (() -> Void)?

        init() {
            super.init(frame: .zero)
            button.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            button.imagePosition = .imageOnly
            button.bezelStyle = .accessoryBarAction
            button.appearance = NSAppearance(named: .darkAqua)
            button.contentTintColor = .white
            button.target = self
            button.action = #selector(closePlayer)
            addSubview(button)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                    center.addObserver(self, selector: #selector(windowModeChanged), name: name, object: window)
                }
            }
            needsLayout = true
        }

        override func layout() {
            super.layout()
            let size: CGFloat = 28
            var x = bounds.minX + 8
            var centerY = bounds.maxY - 6 - size / 2
            if let window, !window.styleMask.contains(.fullScreen) {
                let controls: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
                let visibleFrames = controls.compactMap { type -> NSRect? in
                    guard let control = window.standardWindowButton(type), control.window === window,
                          !control.isHiddenOrHasHiddenAncestor else { return nil }
                    return convert(control.convert(control.bounds, to: nil), from: nil)
                }
                if let rightmost = visibleFrames.max(by: { $0.maxX < $1.maxX }) {
                    x = rightmost.maxX + 6
                    centerY = rightmost.midY
                }
            }
            button.frame = NSRect(x: x, y: centerY - size / 2, width: size, height: size)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let hit = super.hitTest(point)
            return hit === self ? nil : hit
        }

        @objc private func windowModeChanged() { needsLayout = true }
        @objc private func closePlayer() { onClose?() }
    }
}
