package github.realtvop.aonsoku.ui.companion

import github.realtvop.aonsoku.sdk.generated.CompanionDiscoveryResult
import github.realtvop.aonsoku.sdk.generated.CompanionProvider
import github.realtvop.aonsoku.sdk.generated.CompanionProviderStatus
import github.realtvop.aonsoku.sdk.generated.CompanionSection

/**
 * The parts of Discover's landing, shown one at a time. The rules here are
 * those of `packages/core/src/companion/explore.ts`.
 */
internal enum class ExploreTab(val id: String, val titleKey: String) {
    ForYou("for-you", "companion.explore.feeds.for-you"),
    NewReleases("new-releases", "companion.explore.feeds.new-releases"),
    Stations("stations", "companion.explore.stations"),
    ;

    /** Whether [provider] can fill the tab now. */
    fun isFilledBy(provider: CompanionProvider): Boolean = when {
        provider.status == CompanionProviderStatus.Unavailable -> false
        this == Stations -> provider.stations == true
        else -> provider.feeds.orEmpty().any { ofFeed(it) == this }
    }

    companion object {
        /**
         * The tab a feed belongs to: a plugin's own feeds go with For You.
         * Null for the charts, which older servers still send.
         */
        fun ofFeed(feed: String?): ExploreTab? = when (feed) {
            "charts" -> null
            NewReleases.id -> NewReleases
            else -> ForYou
        }
    }
}

/** What one provider has on a tab: sections, or stations. */
internal data class ExploreGroup(
    val provider: String,
    val sections: List<CompanionSection> = emptyList(),
    val stations: List<CompanionDiscoveryResult> = emptyList(),
)

/** Sections one provider shows on a tab before See more. */
internal const val EXPLORE_GROUP_SECTIONS = 6

/** A tab's content by provider, in the server's order, or of [only] one. */
internal fun exploreGroups(
    tab: ExploreTab,
    sections: List<CompanionSection>,
    stations: List<CompanionDiscoveryResult>,
    only: String?,
): List<ExploreGroup> {
    val groups = if (tab == ExploreTab.Stations) {
        stations.groupBy { it.provider }.map { (provider, items) -> ExploreGroup(provider, stations = items) }
    } else {
        sections.filter { ExploreTab.ofFeed(it.feed) == tab }
            .groupBy { it.provider }
            .map { (provider, items) -> ExploreGroup(provider, sections = items) }
    }
    return groups.filter { only == null || it.provider == only }
}
