import AonsokuKit
import SwiftUI
import UIKit

/// Presents what the router and the player ask for over whatever is on
/// screen, Now Playing included: the account sheet, the global sheets and
/// the confirmation alerts. Each one presents from the topmost controller,
/// because a controller that already presents cannot present again. The
/// alerts wait while a global sheet is up, as they did in SwiftUI.
@MainActor
final class GlobalPresenter: NSObject, UIAdaptivePresentationControllerDelegate {
    private let context: AppContext
    private weak var host: UIViewController?
    private weak var accountSheet: UIViewController?
    private var shownSheet: (id: String, controller: Weak<UIViewController>)?
    private weak var alert: UIAlertController?
    private var shownAlert: AlertKind?
    /// A presentation or dismissal is under way; the next step waits for it.
    private var isBusy = false
    private var token: ObservationToken?

    private enum AlertKind: Equatable {
        case replacement
        case playlistDeletion(id: String)
        case songRemoval(PlaylistSongRemoval)
    }

    private struct Weak<T: AnyObject> {
        weak var value: T?
    }

    init(context: AppContext, host: UIViewController) {
        self.context = context
        self.host = host
        super.init()
        token = observe { [weak self] in self?.reconcile() }
    }

    func stop() {
        token?.cancel()
        token = nil
    }

    // MARK: Reconciling

    private func reconcile() {
        // Read everything first, so the observer follows all of it.
        let router = context.router
        let wantsAccount = router.isAccountPresented
        let wantedSheet = router.sheet
        let replacement = context.player.pendingReplacement
        let deletion = router.playlistPendingDeletion
        let removal = router.playlistSongRemoval
        let wantedAlert: AlertKind? = if wantedSheet != nil {
            nil
        } else if replacement != nil {
            .replacement
        } else if let deletion {
            .playlistDeletion(id: deletion.id)
        } else if let removal {
            .songRemoval(removal)
        } else {
            nil
        }

        guard !isBusy, let host, host.viewIfLoaded?.window != nil else { return }
        let top = topmost(from: host)
        if let coordinator = top.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                DispatchQueue.main.async { self?.reconcile() }
            }
            return
        }

        // Dismiss what is no longer wanted, topmost first.
        if let alert, alert.presentingViewController != nil, shownAlert != wantedAlert {
            dismiss(alert)
            return
        }
        if let shownSheet, let controller = shownSheet.controller.value, controller.presentingViewController != nil,
           wantedSheet?.id != shownSheet.id {
            dismiss(controller)
            return
        }
        if let accountSheet, accountSheet.presentingViewController != nil, !wantsAccount {
            dismiss(accountSheet)
            return
        }

        // Present what is wanted and missing, bottom first.
        if wantsAccount, accountSheet?.presentingViewController == nil {
            presentAccount(from: top)
            return
        }
        if let wantedSheet, shownSheet?.id != wantedSheet.id || shownSheet?.controller.value?.presentingViewController == nil {
            present(wantedSheet, from: top)
            return
        }
        if let wantedAlert, alert?.presentingViewController == nil {
            presentAlert(wantedAlert, from: top)
        }
    }

    private func topmost(from host: UIViewController) -> UIViewController {
        var top = host
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    private func dismiss(_ controller: UIViewController) {
        guard let presenter = controller.presentingViewController else { return }
        isBusy = true
        presenter.dismiss(animated: true) { [weak self] in
            self?.finishStep()
        }
    }

    private func show(_ controller: UIViewController, from presenter: UIViewController) {
        isBusy = true
        presenter.present(controller, animated: true) { [weak self] in
            self?.finishStep()
        }
    }

    private func finishStep() {
        isBusy = false
        DispatchQueue.main.async { [weak self] in self?.reconcile() }
    }

    // MARK: Sheets

    private func presentAccount(from presenter: UIViewController) {
        let controller = SheetHost(AccountView(), context: context) { [weak self] in
            guard let self else { return }
            // Closed by a swipe, its close button or signing out.
            if context.router.isAccountPresented { context.router.isAccountPresented = false }
        }
        controller.presentationController?.delegate = self
        accountSheet = controller
        show(controller, from: presenter)
    }

    private func present(_ sheet: GlobalSheet, from presenter: UIViewController) {
        let id = sheet.id
        let controller = SheetHost(GlobalSheetView(sheet: sheet), context: context) { [weak self] in
            guard let self, context.router.sheet?.id == id else { return }
            context.router.sheet = nil
        }
        if sheet.isResizable, let sheetController = controller.sheetPresentationController {
            // `appResizableSheet()`: opens half high and can be pulled up.
            sheetController.detents = [.medium(), .large()]
        }
        controller.presentationController?.delegate = self
        shownSheet = (id, Weak(value: controller))
        show(controller, from: presenter)
    }

    // MARK: Alerts

    private func presentAlert(_ kind: AlertKind, from presenter: UIViewController) {
        let t = context.t
        let router = context.router
        let player = context.player
        let alert: UIAlertController
        switch kind {
        case .replacement:
            alert = UIAlertController(
                title: t("queue.replacementConfirmation.title"),
                message: t("queue.replacementConfirmation.description"), preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: t("queue.replacementConfirmation.replace"), style: .destructive) { _ in
                player.resolveReplacement(.replace)
            })
            // Companion previews only play as the list they came from.
            if player.pendingReplacement?.allowsPlayNext != false {
                alert.addAction(UIAlertAction(title: t("queue.replacementConfirmation.playNext"), style: .default) { _ in
                    player.resolveReplacement(.playNext)
                })
            }
            alert.addAction(UIAlertAction(title: t("generic.cancel"), style: .cancel) { _ in
                player.resolveReplacement(.cancel)
            })
        case .playlistDeletion:
            guard let playlist = router.playlistPendingDeletion else { return }
            alert = UIAlertController(
                title: t("playlist.form.delete.title"),
                message: t("playlist.form.delete.description"), preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: t("options.playlist.delete"), style: .destructive) { [weak self] _ in
                self?.delete(playlist)
            })
            alert.addAction(UIAlertAction(title: t("generic.cancel"), style: .cancel) { _ in
                router.playlistPendingDeletion = nil
            })
        case let .songRemoval(removal):
            alert = UIAlertController(
                title: t("playlist.form.removeSong.title", count: removal.entries.count),
                message: t("playlist.form.removeSong.description"), preferredStyle: .alert
            )
            alert.addAction(UIAlertAction(title: t("options.playlist.removeSong"), style: .destructive) { [weak self] _ in
                self?.remove(removal)
            })
            alert.addAction(UIAlertAction(title: t("generic.cancel"), style: .cancel) { _ in
                router.playlistSongRemoval = nil
            })
        }
        self.alert = alert
        shownAlert = kind
        show(alert, from: presenter)
    }

    private func remove(_ removal: PlaylistSongRemoval) {
        context.router.playlistSongRemoval = nil
        let isSingle = removal.entries.count == 1
        let playlists = context.playlists
        let toasts = context.toasts
        Task {
            do {
                try await playlists.remove(removal.entries, from: removal.playlistId)
                toasts.success(
                    isSingle
                        ? "playlist.form.removeSong.toast.success_one"
                        : "playlist.form.removeSong.toast.success_other"
                )
            } catch is PlaylistChangedError {
                toasts.show(.key("playlist.form.changed"), style: .error)
            } catch {
                toasts.show(
                    error: error,
                    fallbackKey: isSingle
                        ? "playlist.form.removeSong.toast.error_one"
                        : "playlist.form.removeSong.toast.error_other"
                )
            }
        }
    }

    private func delete(_ playlist: Playlist) {
        let router = context.router
        router.playlistPendingDeletion = nil
        let playlists = context.playlists
        let toasts = context.toasts
        Task {
            do {
                try await playlists.delete(playlist.id)
                router.dismissRoutes { $0 == .playlist(id: playlist.id) }
                toasts.success("playlist.form.delete.toast.success")
            } catch {
                toasts.show(error: error, fallbackKey: "playlist.form.delete.toast.error")
            }
        }
    }

    // MARK: UIAdaptivePresentationControllerDelegate

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        (presentationController.presentedViewController as? SheetDismissReporting)?.reportDismissal()
    }
}

private extension GlobalSheet {
    /// The sheets that open half high (`appResizableSheet()`).
    var isResizable: Bool {
        switch self {
        case .songInfo, .addToPlaylist, .reorderPlaylist, .devices, .lyricsSettings: true
        case .createPlaylist, .editPlaylist, .radioEditor: false
        }
    }
}

@MainActor
private protocol SheetDismissReporting: AnyObject {
    func reportDismissal()
}

/// A SwiftUI sheet, until it is rewritten, on the app environment and theme.
/// It reports once that it went away, however it was closed: a swipe, its
/// own close button (SwiftUI's `dismiss`), or a dismissal from code.
private final class SheetHost<Content: View>: UIHostingController<HostedRoot<Content>>, SheetDismissReporting {
    private let once: Once

    private final class Once {
        var action: (() -> Void)?

        func run() {
            let action = action
            self.action = nil
            action?()
        }
    }

    init(_ content: Content, context: AppContext, onDismiss: @escaping () -> Void) {
        once = Once()
        once.action = onDismiss
        super.init(rootView: HostedRoot(content: content, context: context))
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        let once = once
        DispatchQueue.main.async { [weak self] in
            // Still presented: something covered it for a while.
            if let self, presentingViewController != nil { return }
            once.run()
        }
    }

    func reportDismissal() {
        once.run()
    }
}
