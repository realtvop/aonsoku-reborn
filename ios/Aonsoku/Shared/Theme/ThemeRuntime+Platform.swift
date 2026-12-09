import AonsokuKit

#if canImport(UIKit)
import UIKit

extension UIColor {
    /// `token` in the theme in effect where it is drawn: the selected light
    /// or dark theme, as the trait collection's style picks. It follows
    /// style and theme changes without being set again.
    static func theme(_ token: ThemeColor) -> UIColor {
        if let color = themeColors[token] { return color }
        let color = dynamicThemeColor(token)
        themeColors[token] = color
        return color
    }

    private static var themeColors: [ThemeColor: UIColor] = [:]

    private nonisolated static func dynamicThemeColor(_ token: ThemeColor) -> UIColor {
        UIColor { traits in
            ThemeRuntime.palette(for: traits).platformColor(token)
        }
    }
}

/// Carries the theme selection (`ThemeSelection.traitValue`) down a window's
/// hierarchy. Because it affects color appearance, changing it re-resolves
/// every dynamic color under the window, as a switch to dark mode does.
@available(iOS 17, *)
nonisolated struct ThemeTrait: UITraitDefinition {
    /// No selection: colors follow `ThemeRuntime.current`.
    static let defaultValue = 0
    static let affectsColorAppearance = true
    static let identifier = "github.realtvop.aonsoku.theme"
}

extension ThemeRuntime {
    /// The palette `traits` pick: the selection their window carries (on
    /// iOS 17 and later) or the current one, in their interface style.
    nonisolated static func palette(for traits: UITraitCollection) -> ThemePalette {
        var selection = current
        if #available(iOS 17, *), let carried = ThemeSelection(traitValue: traits[ThemeTrait.self]) {
            selection = carried
        }
        return selection.palette(dark: traits.userInterfaceStyle == .dark)
    }

    /// The traits a view that keeps resolved theme colors (in layers, say)
    /// registers for with `registerForTraitChanges(_:handler:)`.
    @available(iOS 17, *)
    static var colorTraits: [UITrait] {
        [UITraitUserInterfaceStyle.self, ThemeTrait.self]
    }

    /// Puts `window` on the theme: the theme mode's interface style, the
    /// primary color as its tint and, on iOS 17 and later, the selection
    /// as a trait. The window follows later changes until it is released.
    func apply(to window: UIWindow) {
        windows.add(window)
        window.tintColor = .theme(.primary)
        window.overrideUserInterfaceStyle = appliedMode.interfaceStyle
        if #available(iOS 17, *) {
            window.traitOverrides[ThemeTrait.self] = Self.current.traitValue
        }
    }

    func refreshWindows(recolor: Bool) {
        let style = appliedMode.interfaceStyle
        for window in windows.allObjects {
            if #available(iOS 17, *) {
                window.traitOverrides[ThemeTrait.self] = Self.current.traitValue
                window.overrideUserInterfaceStyle = style
            } else {
                Self.applyWithoutTraits(style, to: window, recolor: recolor)
            }
        }
    }

    /// iOS 16 has no custom traits, so its dynamic colors read `current`.
    /// When the selected theme changes but the window's style does not,
    /// the window switches to the other style and back, laying out after
    /// each switch so the trait change reaches every view at once. That is
    /// the change a switch to dark mode makes, so every dynamic color and
    /// `traitCollectionDidChange(_:)` resolves again; nothing is drawn in
    /// between, because both switches happen before the next frame.
    private static func applyWithoutTraits(
        _ style: UIUserInterfaceStyle,
        to window: UIWindow,
        recolor: Bool
    ) {
        let shown = window.traitCollection.userInterfaceStyle
        let next = style == .unspecified
            ? window.windowScene?.traitCollection.userInterfaceStyle ?? shown
            : style
        guard recolor, shown == next else {
            window.overrideUserInterfaceStyle = style
            return
        }
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            window.overrideUserInterfaceStyle = next == .dark ? .light : .dark
            window.layoutIfNeeded()
            window.overrideUserInterfaceStyle = style
            window.layoutIfNeeded()
            CATransaction.commit()
        }
    }
}

extension ThemeMode {
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: .unspecified
        }
    }
}

#elseif canImport(AppKit)
import AppKit

extension NSColor {
    /// `token` in the theme in effect where it is drawn: the selected light
    /// or dark theme, as the drawing appearance picks. It follows
    /// appearance and theme changes without being set again.
    static func theme(_ token: ThemeColor) -> NSColor {
        if let color = themeColors[token] { return color }
        let color = dynamicThemeColor(token)
        themeColors[token] = color
        return color
    }

    private static var themeColors: [ThemeColor: NSColor] = [:]

    private nonisolated static func dynamicThemeColor(_ token: ThemeColor) -> NSColor {
        NSColor(name: nil) { appearance in
            ThemeRuntime.palette(for: appearance).platformColor(token)
        }
    }
}

extension ThemeRuntime {
    /// The palette of the current selection in `appearance`'s style.
    nonisolated static func palette(for appearance: NSAppearance) -> ThemePalette {
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return current.palette(dark: isDark)
    }

    /// Puts `window` on the theme mode's appearance. It follows later
    /// changes until it is released. AppKit has no window tint: controls
    /// take `.theme(.primary)` as their `contentTintColor`.
    func apply(to window: NSWindow) {
        windows.add(window)
        window.appearance = appliedMode.appearance
    }

    func refreshWindows(recolor: Bool) {
        let appearance = appliedMode.appearance
        for window in windows.allObjects {
            if window.appearance?.name != appearance?.name {
                window.appearance = appearance
            }
            if recolor, let root = window.contentView?.superview ?? window.contentView {
                Self.recolor(root)
            }
        }
    }

    /// AppKit has no custom appearance traits, so dynamic colors read
    /// `current`, and AppKit resolves them as it draws. A theme change marks
    /// every view for display and tells it its appearance changed, so views
    /// that keep resolved colors (in `updateLayer()` or
    /// `viewDidChangeEffectiveAppearance()`) resolve them again.
    private static func recolor(_ view: NSView) {
        view.viewDidChangeEffectiveAppearance()
        view.needsDisplay = true
        view.subviews.forEach(recolor)
    }
}

extension ThemeMode {
    var appearance: NSAppearance? {
        switch self {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: nil
        }
    }
}
#endif
