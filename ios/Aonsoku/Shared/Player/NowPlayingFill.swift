import AonsokuKit

/// The full player's one opaque background, for every page and pinned
/// header: the cover's RMS average color blended at the configured
/// intensity over the selected dark theme's background, as the web player
/// colors it, under the player's light controls. Blending before drawing
/// keeps translucent layers from showing the theme through.
nonisolated enum NowPlayingFill {
    static func color(palette: ArtworkPalette?, appearance: AppearanceSettings) -> RGBColor {
        let base = appearance.darkTheme.palette.rgb(.background)
        guard let cover = palette?.average ?? palette?.colors.first else { return base }
        let amount = min(max(appearance.nowPlayingColorIntensity, 0), 1)
        return RGBColor(
            red: base.red + (cover.red - base.red) * amount,
            green: base.green + (cover.green - base.green) * amount,
            blue: base.blue + (cover.blue - base.blue) * amount
        )
    }

    /// A new cover's colors fade in with this spring; Reduce Motion fades
    /// linearly for `PlayerMotion.reducedDuration`.
    static let transition = PlayerMotion.palette
}
