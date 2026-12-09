import AonsokuKit
import UIKit

/// The shell before iOS 26 on iPhone and in compact iPad windows: a tab bar
/// with Home, Library and Search, each tab a stack following the router,
/// and the mini player's slot above the tab bar.
final class LegacyTabShell: NSObject, LegacyShell, UITabBarControllerDelegate, RouteStackShell {
    var controller: UIViewController { tabBarController }
    var onNeedsUpdate: (() -> Void)?

    private let environment: ShellEnvironment
    private let tabBarController = UITabBarController()
    private let tabs: [AppTab] = [.home, .library, .search]
    private var stacks: [RouteStackController] = []
    private var language: AppLanguage?

    private var router: Router { environment.router }

    init(environment: ShellEnvironment) {
        self.environment = environment
        super.init()
        stacks = tabs.map { tab in
            let stack = RouteStackController(tab: tab, environment: environment)
            stack.shell = self
            return stack
        }
        tabBarController.delegate = self
        tabBarController.view.backgroundColor = .clear
        tabBarController.setViewControllers(stacks, animated: false)
        for stack in stacks {
            stack.follow(router.path(for: stack.appTab), animated: false)
        }
    }

    func update(from configuration: LegacyShellConfiguration) {
        if language != configuration.language {
            language = configuration.language
            let t = environment.context.t
            for stack in stacks {
                stack.tabBarItem = switch stack.appTab {
                case .home: UITabBarItem(title: t("sidebar.home"), image: UIImage(systemName: "house.fill"), tag: 0)
                case .library:
                    UITabBarItem(title: t("sidebar.library"), image: UIImage(systemName: "books.vertical.fill"), tag: 1)
                default:
                    UITabBarItem(title: t("sidebar.miniSearch"), image: UIImage(systemName: "magnifyingglass"), tag: 2)
                }
            }
        }
        let selected = stacks.first { $0.appTab == configuration.selectedTab }
        if let selected, tabBarController.selectedViewController !== selected {
            tabBarController.selectedViewController = selected
        }
        for stack in stacks {
            stack.follow(router.path(for: stack.appTab), animated: true)
            stack.setStatusBarBlurHidden(false)
            stack.updatePlayerSlot(
                .legacyMini, isActive: stack === selected, isSidebarShown: false,
                sidebarLayoutRevision: configuration.sidebarLayoutRevision,
                hasBottomInset: configuration.hasBottomInset
            )
        }
    }

    // MARK: UITabBarControllerDelegate

    func tabBarController(
        _ tabBarController: UITabBarController, shouldSelect viewController: UIViewController
    ) -> Bool {
        guard let stack = viewController as? RouteStackController else { return true }
        if stack.appTab == router.selectedTab {
            // Selecting the selected tab again returns it to its root.
            router.select(stack.appTab)
            return false
        }
        return true
    }

    func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
        guard let stack = viewController as? RouteStackController, stack.appTab != router.selectedTab else { return }
        router.select(stack.appTab)
    }

    // MARK: RouteStackShell

    func stack(_ stack: RouteStackController, shouldTakeOverPopTo index: Int) -> Bool { false }

    func stackDidStartPop(_ stack: RouteStackController) {}

    func stackDidSettle(_ stack: RouteStackController) {
        DispatchQueue.main.async { [weak self] in self?.onNeedsUpdate?() }
    }
}
