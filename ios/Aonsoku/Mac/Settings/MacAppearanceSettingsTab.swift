import AonsokuKit
import Perception
import SwiftUI

/// Appearance preferences: light/dark/system mode picker, web-compatible color
/// themes, and Now Playing cover color intensity.
struct MacAppearanceSettingsTab: View {
    @Environment(SettingsStore.self) private var settings
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let mode = settings.settings.appearance.themeMode
            MacSettingsForm {
                Section(t("theme.label")) {
                    AppearanceModePicker(selection: settings.binding(\.appearance.themeMode))
                }

                if mode != .dark {
                    Section(t("theme.light")) {
                        MacThemeGrid(
                            themes: AppTheme.lightThemes,
                            selection: settings.binding(\.appearance.lightTheme)
                        )
                    }
                }

                if mode != .light {
                    Section(t("theme.dark")) {
                        MacThemeGrid(
                            themes: AppTheme.darkThemes,
                            selection: settings.binding(\.appearance.darkTheme)
                        )
                    }
                }

                Section {
                    let intensity = settings.binding(\.appearance.nowPlayingColorIntensity)
                    LabeledContent(t("settings.appearance.colors.queue.intensity")) {
                        HStack(spacing: 12) {
                            Slider(value: intensity, in: AppearanceSettings.colorIntensityRange, step: 0.05)
                                .frame(minWidth: 160, maxWidth: 220)
                                .accessibilityLabel(t("settings.appearance.colors.queue.intensity"))
                            Text(intensity.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .frame(width: 40, alignment: .trailing)
                        }
                    }
                } header: {
                    Text(t("settings.appearance.queue.group"))
                } footer: {
                    Text(t("settings.appearance.queue.description"))
                }
            }
            .animation(.smooth, value: mode)
        }
    }
}

/// Visual 3-option appearance mode selector matching macOS System Settings.
private struct AppearanceModePicker: View {
    @Binding var selection: ThemeMode
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 18) {
                ForEach(ThemeMode.allCases, id: \.self) { mode in
                    let isSelected = selection == mode
                    Button {
                        selection = mode
                    } label: {
                        VStack(spacing: 6) {
                            AppearanceModeThumbnail(mode: mode)
                                .frame(width: 68, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary.opacity(0.16)),
                                            lineWidth: isSelected ? 2.5 : 1
                                        )
                                }
                            Text(t(mode.labelKey))
                                .font(.caption)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(t(mode.labelKey))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }
}

private struct AppearanceModeThumbnail: View {
    let mode: ThemeMode

    var body: some View {
        switch mode {
        case .light:
            windowSample(isDark: false)
        case .dark:
            windowSample(isDark: true)
        case .system:
            GeometryReader { proxy in
                ZStack {
                    windowSample(isDark: false)
                    windowSample(isDark: true)
                        .mask(
                            HStack(spacing: 0) {
                                Color.clear.frame(width: proxy.size.width / 2)
                                Color.black
                            }
                        )
                }
            }
        }
    }

    private func windowSample(isDark: Bool) -> some View {
        let bg = isDark ? Color(white: 0.14) : Color(white: 0.96)
        let sidebar = isDark ? Color(white: 0.20) : Color(white: 0.90)
        let card = isDark ? Color(white: 0.24) : Color.white
        return HStack(spacing: 0) {
            sidebar.frame(width: 20)
            ZStack(alignment: .topLeading) {
                bg
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 2) {
                        Circle().fill(Color.red.opacity(0.8)).frame(width: 4, height: 4)
                        Circle().fill(Color.yellow.opacity(0.8)).frame(width: 4, height: 4)
                        Circle().fill(Color.green.opacity(0.8)).frame(width: 4, height: 4)
                    }
                    RoundedRectangle(cornerRadius: 3)
                        .fill(card)
                        .frame(height: 18)
                }
                .padding(5)
            }
        }
    }
}

/// Adaptive grid of miniature theme previews.
private struct MacThemeGrid: View {
    let themes: [AppTheme]
    @Binding var selection: AppTheme

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 14) {
                ForEach(themes) { theme in
                    MacThemeCard(
                        theme: theme,
                        title: t(theme.labelKey),
                        isSelected: selection == theme
                    ) {
                        selection = theme
                    }
                }
            }
            .padding(.vertical, 6)
        }
    }
}

private struct MacThemeCard: View {
    let theme: AppTheme
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                MacThemePreview(palette: theme.palette)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(borderStyle, lineWidth: isSelected ? 2.5 : 1)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.body)
                                .foregroundStyle(.white, Color.accentColor)
                                .padding(5)
                        }
                    }
                Text(title)
                    .font(.caption)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var borderStyle: AnyShapeStyle {
        if isSelected {
            AnyShapeStyle(Color.accentColor)
        } else if isHovered {
            AnyShapeStyle(.primary.opacity(0.28))
        } else {
            AnyShapeStyle(.primary.opacity(0.12))
        }
    }
}

private struct MacThemePreview: View {
    let palette: ThemePalette

    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(palette.background)
            .frame(height: 60)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    Capsule()
                        .fill(palette.foreground.opacity(0.85))
                        .frame(width: 34, height: 5)
                    Capsule()
                        .fill(palette.mutedForeground.opacity(0.7))
                        .frame(width: 48, height: 4)
                    Spacer(minLength: 0)
                    HStack(spacing: 4) {
                        Capsule()
                            .fill(palette.primary)
                            .frame(width: 24, height: 9)
                        Capsule()
                            .fill(palette.secondary)
                            .frame(width: 16, height: 9)
                    }
                }
                .padding(9)
            }
            .accessibilityHidden(true)
    }
}
