import AppKit
import SwiftUI

/// Calls `action` when the sidebar's selected row is clicked again, which the
/// list does not report, since its selection stays. Apple Music and the iPad's
/// sidebar take the section back to its root then. Placed behind the sidebar's
/// list.
struct MacSidebarReclick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) {
        view.action = action
        view.attach()
    }

    final class Reader: NSView, NSGestureRecognizerDelegate {
        var action: (() -> Void)?

        private lazy var recognizer: NSClickGestureRecognizer = {
            let recognizer = NSClickGestureRecognizer(target: self, action: #selector(clicked))
            // The list still gets each click, to select and drag its rows.
            recognizer.delaysPrimaryMouseButtonEvents = false
            recognizer.delegate = self
            return recognizer
        }()

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
            // The list may be set up after this view arrives.
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        func attach() {
            guard window != nil, recognizer.view?.window == nil, let table = sidebarTable() else { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            table.addGestureRecognizer(recognizer)
        }

        /// The list beside this view, looked for in the sidebar's column only.
        private func sidebarTable() -> NSTableView? {
            var ancestor = superview
            while let view = ancestor, !(view is NSSplitView) {
                if let table = Self.table(in: view) { return table }
                ancestor = view.superview
            }
            return nil
        }

        private static func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for subview in view.subviews {
                if let table = table(in: subview) { return table }
            }
            return nil
        }

        @objc private func clicked(_ recognizer: NSClickGestureRecognizer) {
            guard let table = recognizer.view as? NSTableView else { return }
            let row = table.row(at: recognizer.location(in: table))
            if row >= 0, row == table.selectedRow { action?() }
        }

        /// A Control-click is a right-click, for the row's menu.
        func gestureRecognizer(_ gestureRecognizer: NSGestureRecognizer, shouldAttemptToRecognizeWith event: NSEvent) -> Bool {
            !event.modifierFlags.contains(.control)
        }

        func gestureRecognizer(
            _ gestureRecognizer: NSGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: NSGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
