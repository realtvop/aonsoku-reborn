import AonsokuKit
import Perception
import SwiftUI

// MARK: - Tokens

// `HSL`, `ThemeColor`, `ThemePalette` and the palettes live in
// `Shared/Theme/ThemePalette.swift`; this file reads them as SwiftUI colors.

extension HSL {
    var color: Color {
        Color(rgb)
    }
}

extension ThemePalette {
    /// Bars, cards and menus: the web `--background`.
    var background: Color { color(.background) }
    /// Behind every page: the web `--background-foreground`, which the web
    /// paints on its body.
    var page: Color { color(.page) }
    var foreground: Color { color(.foreground) }
    var card: Color { color(.card) }
    var primary: Color { color(.primary) }
    var primaryForeground: Color { color(.primaryForeground) }
    var secondary: Color { color(.secondary) }
    var secondaryForeground: Color { color(.secondaryForeground) }
    var muted: Color { color(.muted) }
    var mutedForeground: Color { color(.mutedForeground) }
    var accent: Color { color(.accent) }
    var accentForeground: Color { color(.accentForeground) }
    var destructive: Color { color(.destructive) }
    var border: Color { color(.border) }
    /// Behind grouped lists and forms.
    var groupedBackground: Color { color(.groupedBackground) }
    /// Grouped rows, cards and other raised surfaces.
    var elevated: Color { color(.elevated) }

    func color(_ token: ThemeColor) -> Color {
        Color(rgb(token))
    }
}

/// Environment-reading modifiers keep iOS 16 on the selected theme, before
/// custom ShapeStyle resolution existed.
extension ThemeColor {
    func resolve(in environment: EnvironmentValues) -> Color {
        color(in: environment.themeContext.palette)
    }

    func color(in palette: ThemePalette) -> Color {
        palette.color(self)
    }
}

@available(iOS 17, *)
extension ThemeColor: ShapeStyle {}

extension View {
    func themeForeground(_ color: ThemeColor, opacity: Double = 1) -> some View {
        modifier(ThemeForegroundModifier(color: color, opacity: opacity))
    }

    func themeBackground<S: Shape>(_ color: ThemeColor, in shape: S) -> some View {
        modifier(ThemeShapeBackground(color: color, shape: shape))
    }
}

extension Shape {
    func themeFill(_ color: ThemeColor, opacity: Double = 1) -> some View {
        ThemeFilledShape(shape: self, color: color, opacity: opacity)
    }
}

private struct ThemeForegroundModifier: ViewModifier {
    let color: ThemeColor
    let opacity: Double
    @Environment(\.themeContext) private var theme

    func body(content: Content) -> some View {
        content.foregroundStyle(color.color(in: theme.palette).opacity(opacity))
    }
}

private struct ThemeShapeBackground<S: Shape>: ViewModifier {
    let color: ThemeColor
    let shape: S
    @Environment(\.themeContext) private var theme

    func body(content: Content) -> some View {
        content.background(color.color(in: theme.palette), in: shape)
    }
}

private struct ThemeFilledShape<S: Shape>: View {
    let shape: S
    let color: ThemeColor
    let opacity: Double
    @Environment(\.themeContext) private var theme

    var body: some View {
        shape.fill(color.color(in: theme.palette).opacity(opacity))
    }
}

// MARK: - Environment

/// The theme in effect for the current color scheme. Every theme, the
/// default light and dark ones included, paints its own backgrounds, so the
/// app wears the same colors as the web app.
struct ThemeContext: Equatable {
    var theme: AppTheme
    var palette: ThemePalette

    init(theme: AppTheme) {
        self.theme = theme
        palette = theme.palette
    }
}

extension EnvironmentValues {
    @Entry var themeContext = ThemeContext(theme: .dark)
}

/// Applies the user's appearance settings: the color scheme, the active
/// theme and its accent.
private struct ThemeRootModifier: ViewModifier {
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var systemScheme

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let appearance = settings.settings.appearance
            let preferred: ColorScheme? = switch appearance.themeMode {
            case .light: .light
            case .dark: .dark
            case .system: nil
            }
            let scheme = preferred ?? systemScheme
            let theme = scheme == .dark ? appearance.darkTheme : appearance.lightTheme
            let context = ThemeContext(theme: theme)
            content
                .environment(\.themeContext, context)
                .tint(context.palette.primary)
                .preferredColorScheme(preferred)
        }
    }
}

extension View {
    /// Applies the appearance settings. Use once per window root.
    func themeRoot() -> some View {
        modifier(ThemeRootModifier())
    }

    /// Paints the theme's background behind a scroll view or list.
    func themedBackground(grouped: Bool = false) -> some View {
        modifier(ThemedBackgroundModifier(grouped: grouped))
    }

    /// Gives list rows the theme's surface: raised in a grouped list, the
    /// page's own background in a plain one, with separators in the theme's
    /// border color. Apply to a `Section` or row.
    func themedRow(plain: Bool = false) -> some View {
        modifier(ThemedRowModifier(plain: plain))
    }
}

private struct ThemedBackgroundModifier: ViewModifier {
    @Environment(\.themeContext) private var theme
    let grouped: Bool

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .scrollContentBackground(.hidden)
                .background {
                    WithPerceptionTracking {
                        (grouped ? theme.palette.groupedBackground : theme.palette.page)
                            .ignoresSafeArea()
                    }
                }
        }
    }
}

private struct ThemedRowModifier: ViewModifier {
    @Environment(\.themeContext) private var theme
    let plain: Bool

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .listRowBackground(plain ? Color.clear : theme.palette.elevated)
                .listRowSeparatorTint(theme.palette.border)
        }
    }
}

// MARK: - Grouped containers

/// A `Form` in the theme's grouped colors: rows on the raised surface over
/// the grouped background. Rows can still set their own background.
struct ThemedForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            Form {
                Group {
                    content
                }
                .themedRow()
            }
            .scrollDismissesKeyboard(.interactively)
            .appGroupedFormStyle()
            .themedBackground(grouped: true)
        }
    }
}

/// A grouped `List` in the theme's colors, like `ThemedForm`.
struct ThemedList<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            #if os(macOS)
            // A Mac List has no inset grouped style and draws its sections
            // edge to edge; a grouped Form draws them as rounded groups.
            Form {
                Group {
                    content
                }
                .themedRow()
            }
            .formStyle(.grouped)
            .themedBackground(grouped: true)
            #else
            List {
                Group {
                    content
                }
                .themedRow()
            }
            .themedBackground(grouped: true)
            #endif
        }
    }
}
