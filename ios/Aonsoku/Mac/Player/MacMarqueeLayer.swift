import AppKit
import QuartzCore
import SwiftUI

/// Draw the text once and translate its copies inside a fixed fade mask.
struct MacMarqueeLayer: NSViewRepresentable {
    let text: String
    let color: Color
    let gap: CGFloat
    let speed: CGFloat
    let pause: Double
    let leadingFade: CGFloat
    let trailingFade: CGFloat

    func makeNSView(context: Context) -> LayerView {
        LayerView(frame: .zero)
    }

    func updateNSView(_ view: LayerView, context: Context) {
        let environment = context.environment
        view.setText(Style(
            text: text, color: color, font: environment.font, scheme: environment.colorScheme,
            dynamicTypeSize: environment.dynamicTypeSize, scale: environment.displayScale
        ))
        view.setMotion(Motion(
            gap: gap, speed: speed, pause: pause, leadingFade: leadingFade, trailingFade: trailingFade
        ))
    }

    struct Style: Equatable {
        let text: String
        let color: Color
        let font: Font?
        let scheme: ColorScheme
        let dynamicTypeSize: DynamicTypeSize
        let scale: CGFloat
    }

    struct Motion: Equatable {
        let gap: CGFloat
        let speed: CGFloat
        let pause: Double
        let leadingFade: CGFloat
        let trailingFade: CGFloat
    }

    final class LayerView: NSView {
        private let track = CALayer()
        private let copies = [CALayer(), CALayer()]
        private let fade = CAGradientLayer()
        private var style: Style?
        private var imageSize = CGSize.zero
        private var motion: Motion?
        private let animationKey = "marquee"

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            let viewport = CALayer()
            layer = viewport
            wantsLayer = true
            viewport.addSublayer(track)
            for copy in copies { track.addSublayer(copy) }
            fade.startPoint = CGPoint(x: 0, y: 0.5)
            fade.endPoint = CGPoint(x: 1, y: 0.5)
            let clear = CGColor(gray: 0, alpha: 0)
            let opaque = CGColor(gray: 0, alpha: 1)
            fade.colors = [clear, opaque, opaque, clear]
            viewport.mask = fade
        }

        required init?(coder: NSCoder) { nil }

        func setText(_ style: Style) {
            guard self.style != style else { return }
            self.style = style
            let renderer = ImageRenderer(content: Text(style.text)
                .font(style.font)
                .foregroundStyle(style.color)
                .fixedSize()
                .environment(\.colorScheme, style.scheme)
                .environment(\.dynamicTypeSize, style.dynamicTypeSize))
            renderer.scale = style.scale
            let image = renderer.cgImage
            imageSize = image.map {
                CGSize(width: CGFloat($0.width) / style.scale, height: CGFloat($0.height) / style.scale)
            } ?? .zero
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for copy in copies {
                copy.contents = image
                copy.contentsScale = style.scale
            }
            CATransaction.commit()
            track.removeAnimation(forKey: animationKey)
            needsLayout = true
        }

        func setMotion(_ motion: Motion) {
            guard self.motion != motion else { return }
            self.motion = motion
            track.removeAnimation(forKey: animationKey)
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard let motion, bounds.width > 0 else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            track.frame = bounds
            fade.frame = bounds
            fade.locations = [
                0, NSNumber(value: Double(motion.leadingFade / bounds.width)),
                NSNumber(value: Double(1 - motion.trailingFade / bounds.width)), 1
            ]
            let stride = imageSize.width + motion.gap
            for (index, copy) in copies.enumerated() {
                copy.frame = CGRect(
                    origin: CGPoint(
                        x: motion.leadingFade + CGFloat(index) * stride,
                        y: (bounds.height - imageSize.height) / 2
                    ),
                    size: imageSize
                )
            }
            CATransaction.commit()
            updateAnimation()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let notifications = NotificationCenter.default
            let name = NSWindow.didChangeOcclusionStateNotification
            notifications.removeObserver(self, name: name, object: nil)
            if let window {
                notifications.addObserver(self, selector: #selector(occlusionChanged(_:)), name: name, object: window)
            }
            updateAnimation()
        }

        @objc private func occlusionChanged(_ notification: Notification) {
            updateAnimation()
        }

        private func updateAnimation() {
            guard let motion, window?.occlusionState.contains(.visible) == true,
                  imageSize.width > 0, bounds.width > 0, motion.speed > 0 else {
                track.removeAnimation(forKey: animationKey)
                return
            }
            guard track.animation(forKey: animationKey) == nil else { return }
            let distance = imageSize.width + motion.gap
            let duration = motion.pause + Double(distance / motion.speed)
            let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
            animation.values = [0, 0, -distance]
            animation.keyTimes = [0, NSNumber(value: motion.pause / duration), 1]
            animation.duration = duration
            animation.repeatCount = .infinity
            animation.calculationMode = .linear
            track.add(animation, forKey: animationKey)
        }
    }
}
