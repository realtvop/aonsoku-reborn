import AonsokuKit
import Foundation
import os
import Perception

/// The selected light and dark themes.
nonisolated struct ThemeSelection: Hashable, Sendable {
    var light: AppTheme
    var dark: AppTheme

    static let standard = ThemeSelection(light: .light, dark: .dark)

    init(light: AppTheme, dark: AppTheme) {
        self.light = light
        self.dark = dark
    }

    init(_ appearance: AppearanceSettings) {
        self.init(light: appearance.lightTheme, dark: appearance.darkTheme)
    }

    func theme(dark isDark: Bool) -> AppTheme {
        isDark ? dark : light
    }

    func palette(dark isDark: Bool) -> ThemePalette {
        theme(dark: isDark).palette
    }

    /// The selection as one number, for a trait value; never 0.
    var traitValue: Int {
        1 + Self.index(of: light) * Self.themes.count + Self.index(of: dark)
    }

    /// The selection `traitValue` stands for; nil for 0, the trait's default.
    init?(traitValue: Int) {
        let value = traitValue - 1
        let count = Self.themes.count
        guard value >= 0, value < count * count else { return nil }
        self.init(light: Self.themes[value / count], dark: Self.themes[value % count])
    }

    private static let themes = AppTheme.allCases

    private static func index(of theme: AppTheme) -> Int {
        themes.firstIndex(of: theme) ?? 0
    }
}

/// The appearance settings for UIKit and AppKit: the theme mode and the
/// selected themes. `PlatformColor.theme(_:)` colors resolve against it, and
/// windows given to `apply(to:)` follow it (`ThemeRuntime+Platform.swift`).
@MainActor
@Perceptible
final class ThemeRuntime {
    static let shared = ThemeRuntime()

    private(set) var mode: ThemeMode = .system
    private(set) var selection: ThemeSelection = .standard

    /// The windows `apply(to:)` keeps on the theme, held weakly.
    @PerceptionIgnored let windows = NSHashTable<PlatformWindow>.weakObjects()
    @PerceptionIgnored private(set) var appliedMode: ThemeMode = .system
    @PerceptionIgnored private var settingsObservation: ObservationToken?
    @PerceptionIgnored private weak var boundSettings: SettingsStore?

    private init() {}

    /// The selection on any thread, for dynamic colors resolving outside a
    /// window that carries it.
    nonisolated static var current: ThemeSelection {
        state.withLock { $0 }
    }

    private nonisolated static let state = OSAllocatedUnfairLock(initialState: ThemeSelection.standard)

    /// Follows the appearance settings from now on. Call once at launch,
    /// before the first window is themed.
    func bind(to settings: SettingsStore) {
        guard boundSettings !== settings else { return }
        boundSettings = settings
        settingsObservation = ObservationToken.start { [weak self, weak settings] in
            guard let self, let settings else { return }
            self.update(settings.settings.appearance)
        }
    }

    /// The palette of the selected light or dark theme. Read inside
    /// `observe` to follow theme changes.
    func palette(dark isDark: Bool) -> ThemePalette {
        selection.palette(dark: isDark)
    }

    private func update(_ appearance: AppearanceSettings) {
        let selection = ThemeSelection(appearance)
        let selectionChanged = Self.current != selection
        let modeChanged = appliedMode != appearance.themeMode
        guard selectionChanged || modeChanged else { return }
        Self.state.withLock { $0 = selection }
        appliedMode = appearance.themeMode
        if modeChanged { mode = appearance.themeMode }
        if selectionChanged { self.selection = selection }
        refreshWindows(recolor: selectionChanged)
    }
}
