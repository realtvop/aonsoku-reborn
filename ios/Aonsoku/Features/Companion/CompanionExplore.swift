import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// The parts of Discovery's landing, shown one at a time. The rules here
/// are those of `packages/core/src/companion/explore.ts`.
enum CompanionExploreTab: String, CaseIterable {
    case forYou = "for-you"
    case newReleases = "new-releases"
    case stations

    /// The tab a feed belongs to: a plugin's own feeds go with For You. Nil
    /// for the charts, which older servers still send.
    init?(feed: String?) {
        switch feed {
        case "charts": return nil
        case "new-releases": self = .newReleases
        default: self = .forYou
        }
    }

    var titleKey: String {
        self == .stations ? "companion.explore.stations" : "companion.explore.feeds.\(rawValue)"
    }

    /// Whether the provider can fill the tab now.
    func isFilled(by provider: CompanionProvider) -> Bool {
        guard provider.status != .unavailable else { return false }
        if self == .stations { return provider.stations == true }
        return (provider.feeds ?? []).contains { CompanionExploreTab(feed: $0) == self }
    }
}

/// What one provider has on a tab: sections, or stations.
struct CompanionExploreGroup: Identifiable {
    /// The sections a provider shows before See more.
    static let sectionLimit = 6

    let provider: String
    var sections: [CompanionSection] = []
    var stations: [CompanionDiscoveryResult] = []

    var id: String { provider }

    /// The tab's content by provider, in the server's order; only of the
    /// providers chosen, unless none is.
    static func groups(
        of tab: CompanionExploreTab,
        sections: [CompanionSection],
        stations: [CompanionDiscoveryResult],
        providers: Set<String>
    ) -> [CompanionExploreGroup] {
        var groups: [CompanionExploreGroup] = []
        func add(_ provider: String, _ change: (inout CompanionExploreGroup) -> Void) {
            guard providers.isEmpty || providers.contains(provider) else { return }
            if let index = groups.firstIndex(where: { $0.provider == provider }) {
                change(&groups[index])
            } else {
                var group = CompanionExploreGroup(provider: provider)
                change(&group)
                groups.append(group)
            }
        }
        if tab == .stations {
            for station in stations { add(station.provider) { $0.stations.append(station) } }
        } else {
            for section in sections where CompanionExploreTab(feed: section.feed) == tab {
                add(section.provider) { $0.sections.append(section) }
            }
        }
        return groups
    }
}

/// The provider whose sections follow: its icon and name over a line.
struct CompanionProviderHeading: View {
    let provider: String
    let name: String

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ArtworkReader(id: CompanionPreviewSong.providerIconId(provider), size: .small) { icon in
                        if let icon {
                            Image(platformImage: icon)
                                .resizable()
                                .scaledToFill()
                                .background(Color.white)
                        } else {
                            Image(systemName: CompanionSymbols.discovery)
                                .resizable()
                                .scaledToFit()
                                .themeForeground(.mutedForeground)
                        }
                    }
                    .frame(width: 20, height: 20)
                    .clipShape(Circle())
                    .accessibilityHidden(true)
                    Text(name)
                        .font(.subheadline.weight(.medium))
                        .themeForeground(.mutedForeground)
                        .lineLimit(1)
                }
                Divider()
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .pageMargins()
        }
    }
}
