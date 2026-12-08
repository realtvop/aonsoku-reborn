import SwiftUI
import WidgetKit

@main
struct AonsokuWidgetBundle: WidgetBundle {
    var body: some Widget {
        NowPlayingLegacyWidget()
        if #available(iOS 17.0, *) {
            NowPlayingWidget()
        }
    }
}

private let nowPlayingFamilies: [WidgetFamily] = [
    .systemSmall, .systemMedium, .accessoryRectangular,
]

private var galleryStrings: NowPlayingWidgetStrings {
    NowPlayingWidgetSnapshot.load()?.strings ?? .english
}

/// The play/pause widget for iOS 17 and later.
@available(iOS 17.0, *)
struct NowPlayingWidget: Widget {
    var body: some WidgetConfiguration {
        let strings = galleryStrings
        return AppIntentConfiguration(
            kind: NowPlayingWidgetShared.kind,
            intent: NowPlayingWidgetIntent.self,
            provider: NowPlayingProvider()
        ) { entry in
            NowPlayingWidgetView(entry: entry, isInteractive: true)
        }
        .configurationDisplayName(strings.widgetName)
        .description(strings.widgetDescription)
        .supportedFamilies(nowPlayingFamilies)
        // `NowPlayingWidgetView` pads itself (`WidgetMetrics.contentMargin`).
        .contentMarginsDisabled()
    }
}

/// The information-only widget for iOS 16. Later systems offer the
/// interactive widget instead, so this one lists no families there and stays
/// out of the widget gallery.
struct NowPlayingLegacyWidget: Widget {
    private var families: [WidgetFamily] {
        if #available(iOS 17.0, *) { return [] }
        return nowPlayingFamilies
    }

    var body: some WidgetConfiguration {
        let strings = galleryStrings
        return StaticConfiguration(
            kind: NowPlayingWidgetShared.legacyKind,
            provider: NowPlayingLegacyProvider()
        ) { entry in
            NowPlayingWidgetView(entry: entry, isInteractive: false)
        }
        .configurationDisplayName(strings.widgetName)
        .description(strings.widgetDescription)
        .supportedFamilies(families)
    }
}
