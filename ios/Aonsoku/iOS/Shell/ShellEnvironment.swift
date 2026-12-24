import AonsokuKit
import Perception
import SwiftUI
import UIKit

/// Window values the shell's hosted pages read.
@MainActor
@Perceptible
final class TabWindowState {
    var hasBottomInset = true
    var scenePhase: ScenePhase = .inactive
}

/// What one signed-in window's shell shares with its stacks, pages and the
/// player.
@MainActor
final class ShellEnvironment {
    let context: AppContext
    /// The player's page and where the collapsed player docks.
    let nowPlaying = NowPlayingState()
    let padChrome = PadNavigationChromeState()
    let windowState = TabWindowState()

    init(context: AppContext) {
        self.context = context
    }

    var router: Router { context.router }

    /// The root page of `tab`'s stack.
    func makeRoot(for tab: AppTab, header: ScrollingRootHeader?) -> UIViewController {
        hostedPage(
            ShellPage(environment: self) { TabRoot(tab: tab) }
                .environment(\.scrollingRootHeader, header),
            context: context
        )
    }

    /// The page `route` opens on `tab`'s stack.
    func makePage(for route: AppRoute, in tab: AppTab) -> UIViewController {
        hostedPage(
            ShellPage(environment: self) {
                RouteView(route: route)
                    .environment(\.padPageDestination, PadPageDestination(tab: tab, route: route))
            },
            context: context
        )
    }

    /// A hosted view outside the stacks, as the sidebar's account bar.
    func makeHost<Content: View>(_ content: Content) -> HostedPage<ShellPage<Content>> {
        HostedPage(ShellPage(environment: self, reservesPlayerBar: false) { content }, context: context)
    }
}

/// A SwiftUI page of a shell stack, until it is rewritten: the shell's
/// chrome and window state, the iPad bar's clearance and the top scroll
/// edge under the status bar.
struct ShellPage<Content: View>: View {
    let environment: ShellEnvironment
    var reservesPlayerBar = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        page
            .environment(environment.padChrome)
            .environment(environment.windowState)
    }

    @ViewBuilder
    private var page: some View {
        if reservesPlayerBar {
            content()
                .padPlayerBarInset()
                .appStatusBarScrollEdges()
        } else {
            content()
        }
    }
}

/// A tab's root page. A sidebar tab opened by a link offers a way back to
/// where the link was.
private struct TabRoot: View {
    let tab: AppTab
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        WithPerceptionTracking {
            switch tab {
            case .home: HomeView()
            case .library: LibraryView()
            case .search: SearchView()
            default:
                if let route = tab.sidebarRoute(preferences: app.services.preferences) {
                    let canGoBack = router.canReturnFromSidebarTab(tab)
                    let backTitle = app.localizer("navigation.back")
                    RouteView(route: route)
                        .toolbar {
                            if canGoBack {
                                ToolbarItem(placement: .navigationBarLeading) {
                                    Button {
                                        router.returnToSidebarOrigin()
                                    } label: {
                                        Label(backTitle, systemImage: "chevron.backward")
                                            .labelStyle(.iconOnly)
                                    }
                                }
                            }
                        }
                }
            }
        }
    }
}
