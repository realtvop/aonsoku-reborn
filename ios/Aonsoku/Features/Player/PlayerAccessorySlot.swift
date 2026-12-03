import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// The system accessory supplies layout only. The presentation container
/// owns the sole glass surface, both control layouts, and the artwork.
/// While the iPad bar owns the layout, it stays silent.
@available(iOS 26, *)
struct PlayerAccessorySlot: View {
    var publishes = true
    var usesUIKitPlacement = false

    @Environment(PlayerPresentationState.self) private var presentation

    var body: some View {
        if usesUIKitPlacement {
            slot(isInline: nil)
        } else {
            SwiftUIPlayerAccessoryPlacement { isInline in
                slot(isInline: isInline)
            }
        }
    }

    private func slot(isInline: Bool?) -> some View {
        WithPerceptionTracking {
            Color.clear
                .frame(height: MiniPlayerLayout.contentHeight)
                .background {
                    WithPerceptionTracking {
                        PlayerAccessoryLayoutReader(
                            isInline: isInline,
                            isEnabled: publishes,
                            // Interpolate minimization only from this accessory's own
                            // frames, never from the iPad bar's.
                            previousLayout: presentation.accessory?.style == .mini
                                ? presentation.accessory : nil
                        ) { layout in
                            presentation.accessory = layout
                        }
                    }
                }
                // Native accessory hosts are recycled while changing placement.
                // Keep the last destination until a new positive frame replaces it.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Only a SwiftUI tab accessory supplies this environment value.
@available(iOS 26, *)
private struct SwiftUIPlayerAccessoryPlacement<Content: View>: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    let content: (Bool) -> Content

    var body: some View {
        content(placement == .inline)
    }
}

/// Keep native accessory placement/minimization without leaving a second
/// glass pill underneath the moving player. Scope this to the public
/// bottomAccessory.contentView's immediate host, never the tab bar itself.
@available(iOS 26, *)
private struct PlayerAccessoryLayoutReader: UIViewRepresentable {
    /// SwiftUI supplies the placement for its TabView. UIKit supplies a view trait.
    var isInline: Bool?
    var isEnabled: Bool
    var previousLayout: PlayerAccessoryLayout?
    var onChange: (PlayerAccessoryLayout) -> Void

    func makeUIView(context: Context) -> PlayerAccessoryMarkerView {
        PlayerAccessoryMarkerView(
            isInline: isInline, isEnabled: isEnabled,
            previousLayout: previousLayout, onChange: onChange
        )
    }

    func updateUIView(_ view: PlayerAccessoryMarkerView, context: Context) {
        view.update(isInline: isInline, isEnabled: isEnabled, onChange: onChange)
        view.suppressAccessoryGlass()
    }

    static func dismantleUIView(_ view: PlayerAccessoryMarkerView, coordinator: ()) {
        view.stopObserving()
    }
}

@available(iOS 26, *)
final class PlayerAccessoryMarkerView: UIView {
    private var isInline: Bool
    private var swiftUIPlacement: Bool?
    private var isEnabled: Bool
    private var onChange: (PlayerAccessoryLayout) -> Void
    private var updateLink: UIUpdateLink?
    private weak var accessoryContent: UIView?
    private var lastLayout: PlayerAccessoryLayout?
    /// Report the next frame even if it equals the last one, because the
    /// iPad bar replaced the shared layout while this marker was silent.
    private var needsReport = false
    private var startWidth: CGFloat = 0
    private var startProgress: CGFloat = 0

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: MiniPlayerLayout.contentHeight)
    }

    init(
        isInline: Bool?, isEnabled: Bool, previousLayout: PlayerAccessoryLayout?,
        onChange: @escaping (PlayerAccessoryLayout) -> Void
    ) {
        self.isInline = isInline ?? false
        swiftUIPlacement = isInline
        self.isEnabled = isEnabled
        self.onChange = onChange
        lastLayout = previousLayout
        startWidth = previousLayout?.frame.width ?? 0
        startProgress = previousLayout?.compactProgress ?? (self.isInline ? 1 : 0)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { nil }

    func update(
        isInline: Bool?, isEnabled: Bool,
        onChange: @escaping (PlayerAccessoryLayout) -> Void
    ) {
        self.onChange = onChange
        if self.isEnabled != isEnabled {
            self.isEnabled = isEnabled
            needsReport = isEnabled
            if !isEnabled {
                lastLayout = nil
            }
        }
        swiftUIPlacement = isInline
        updatePlacement()
    }

    private func updatePlacement() {
        let isInline = swiftUIPlacement ?? (traitCollection.tabAccessoryEnvironment == .inline)
        guard self.isInline != isInline else { return }
        startWidth = lastLayout?.frame.width ?? bounds.width
        startProgress = lastLayout?.compactProgress ?? (self.isInline ? 1 : 0)
        self.isInline = isInline
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stopObserving()
        guard window != nil else { return }
        suppressAccessoryGlass()
        // Observe UIKit's existing updates; never drive an idle display loop
        // or run a second spring with a different clock from the tab bar.
        let link = UIUpdateLink(view: self) { [weak self] _, _ in
            self?.reportPresentationLayout()
        }
        link.isEnabled = true
        updateLink = link
    }

    func stopObserving() {
        updateLink?.isEnabled = false
        updateLink = nil
        accessoryContent = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        suppressAccessoryGlass()
    }

    private func reportPresentationLayout() {
        guard isEnabled, let window, let accessoryContent,
              isDescendant(of: accessoryContent), !bounds.isEmpty else { return }
        updatePlacement()
        // Walk each ancestor's presentation transform. The layout-only
        // accessory is hidden, so its own presentation layer can be nil
        // while an ancestor is still animating its bounds or position.
        var frame = layer.presentation()?.bounds ?? bounds
        var current: CALayer? = layer
        while let model = current, model !== window.layer {
            let visible = model.presentation() ?? model
            frame = visible.convert(frame, to: visible.superlayer)
            current = model.superlayer
        }
        guard current != nil,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.width.isFinite, frame.height.isFinite,
              frame.width > 0, frame.height > 0 else { return }
        let targetWidth = convert(bounds, to: window).width
        guard targetWidth.isFinite else { return }
        let targetProgress: CGFloat = isInline ? 1 : 0
        var progress = lastLayout?.compactProgress ?? targetProgress
        let distance = targetWidth - startWidth
        if lastLayout != nil, abs(distance) > 1 {
            let fraction = min(max((frame.width - startWidth) / distance, 0), 1)
            progress = startProgress + (targetProgress - startProgress) * fraction
        }
        // UIKit can give its direct accessory content view the entire host height.
        let contentHeight = min(frame.height, MiniPlayerLayout.contentHeight)
        frame = frame.insetBy(dx: 0, dy: (frame.height - contentHeight) / 2)
        let layout = PlayerAccessoryLayout(frame: frame, compactProgress: progress)
        guard needsReport || layout != lastLayout else { return }
        needsReport = false
        lastLayout = layout
        onChange(layout)
    }

    func suppressAccessoryGlass() {
        guard let root = window?.rootViewController else { return }
        suppressAccessoryGlass(in: root)
    }

    private func suppressAccessoryGlass(in controller: UIViewController) {
        if let tabs = controller as? UITabBarController,
           let content = tabs.bottomAccessory?.contentView,
           isDescendant(of: content),
           let host = content.superview,
           host !== tabs.view,
           !tabs.tabBar.isDescendant(of: host) {
            host.isHidden = true
            accessoryContent = content
            // Do not restore this during marker recycling: the native
            // accessory remains layout-only for its entire lifetime.
            return
        }
        for child in controller.children {
            suppressAccessoryGlass(in: child)
        }
    }
}
