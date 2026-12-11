import AppKit
import SwiftUI

nonisolated enum MacPlaylistColumn: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case artist, album, plays, quality, duration

    var id: Self { self }
    var labelKey: String { "table.columns." + rawValue }

    var minimumWidth: CGFloat {
        switch self {
        case .artist, .album: 76
        case .plays: 44
        case .quality: 66
        case .duration: 50
        }
    }

    var alignment: Alignment {
        self == .plays || self == .duration ? .trailing : .leading
    }

    func isVisibleByDefault(at width: CGFloat) -> Bool {
        switch self {
        case .artist: width >= 820
        case .album: width >= 1180
        case .plays, .quality: width >= 1440
        case .duration: true
        }
    }

    func defaultWidth(at width: CGFloat) -> CGFloat {
        switch self {
        case .artist: (width * 0.22).rounded()
        case .album: (width * 0.26).rounded()
        case .plays: 60
        case .quality: 112
        case .duration: 58
        }
    }
}

nonisolated struct MacPlaylistColumnPreferences: Codable, Equatable, Sendable {
    var visibility: [MacPlaylistColumn: Bool] = [:]
    var widths: [MacPlaylistColumn: CGFloat] = [:]
}

nonisolated struct MacPlaylistColumns: Equatable, Sendable {
    let visible: [MacPlaylistColumn]
    private let preferences: MacPlaylistColumnPreferences
    private let viewportWidth: CGFloat

    fileprivate static let spacing: CGFloat = 12
    fileprivate static let statusWidth: CGFloat = 16
    private static let minimumTitleWidth: CGFloat = 148
    fileprivate var idealWidth: CGFloat { max(viewportWidth, Self.minimumTitleWidth) }

    init(width: CGFloat, preferences: MacPlaylistColumnPreferences) {
        viewportWidth = width
        self.preferences = preferences
        visible = MacPlaylistColumn.allCases.filter {
            preferences.visibility[$0] ?? $0.isVisibleByDefault(at: width)
        }
    }

    func subtitle(album: String, artist: String) -> String? {
        let parts = [usesSubtitle(for: .album) ? album : "", usesSubtitle(for: .artist) ? artist : ""]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func usesSubtitle(for column: MacPlaylistColumn) -> Bool {
        preferences.visibility[column] != false && !visible.contains(column)
    }

    @MainActor
    func resizedWidth(_ requested: CGFloat, for column: MacPlaylistColumn) -> CGFloat {
        let otherWidths = visible.filter { $0 != column }.map(\.minimumWidth).reduce(0, +)
        let fixedWidth = Self.statusWidth + Self.spacing * CGFloat(visible.count + 1) + AppMetrics.iconButton + 4
        let available = viewportWidth - Self.minimumTitleWidth - otherWidths - fixedWidth
        let limit = max(column.minimumWidth, available)
        return min(limit, max(column.minimumWidth, requested.rounded()))
    }

    /// Keeps a flexible title alongside fixed metadata tracks. If a window
    /// gets tight, shrink metadata together while keeping their order.
    fileprivate func trackWidths(in width: CGFloat) -> [CGFloat] {
        let fixed = Self.statusWidth + Self.spacing * CGFloat(visible.count + 1)
        let space = max(0, width - fixed)
        let budget = max(0, space - Self.minimumTitleWidth)
        let minimum = visible.map(\.minimumWidth)
        let preferred = visible.map { column in
            max(column.minimumWidth, preferences.widths[column] ?? column.defaultWidth(at: viewportWidth))
        }
        let minimumTotal = minimum.reduce(0, +)
        let preferredTotal = preferred.reduce(0, +)
        let widths: [CGFloat]
        if preferredTotal <= budget {
            widths = preferred
        } else if minimumTotal >= budget {
            widths = minimum.map { ($0 * budget / minimumTotal).rounded(.down) }
        } else {
            let fraction = (budget - minimumTotal) / (preferredTotal - minimumTotal)
            widths = zip(minimum, preferred).map { smallest, ideal in
                (smallest + (ideal - smallest) * fraction).rounded(.down)
            }
        }
        return [max(0, space - widths.reduce(0, +))] + widths + [Self.statusWidth]
    }

    fileprivate func resizeGrips(in bounds: CGRect) -> [ResizeGrip] {
        let widths = trackWidths(in: bounds.width)
        var x = bounds.minX + widths[0]
        return zip(visible, widths.dropFirst()).map { column, width in
            let rect = CGRect(x: x, y: bounds.minY, width: Self.spacing, height: bounds.height)
            x += Self.spacing + width
            return ResizeGrip(column: column, width: width, rect: rect)
        }
    }

    nonisolated fileprivate struct ResizeGrip {
        let column: MacPlaylistColumn
        let width: CGFloat
        let rect: CGRect
    }
}

/// Uses the same width calculation and placements for headings and rows, regardless
/// of the intrinsic sizes of their text, covers and status icons.
struct MacPlaylistColumnsRow<Title: View, Cell: View, Status: View>: View {
    let columns: MacPlaylistColumns
    @ViewBuilder let title: Title
    @ViewBuilder let cell: (MacPlaylistColumn) -> Cell
    @ViewBuilder let status: Status

    var body: some View {
        MacPlaylistTrackLayout(columns: columns) {
            title.frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            ForEach(columns.visible) { column in
                cell(column)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: column.alignment)
            }
            status.frame(minWidth: 0, maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

nonisolated private struct MacPlaylistTrackLayout: SwiftUI.Layout {
    let columns: MacPlaylistColumns

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? columns.idealWidth
        let height = zip(subviews, columns.trackWidths(in: width)).map { view, trackWidth in
            view.sizeThatFits(ProposedViewSize(width: trackWidth, height: nil)).height
        }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (view, width) in zip(subviews, columns.trackWidths(in: bounds.width)) {
            view.place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height)
            )
            x += width + MacPlaylistColumns.spacing
        }
    }
}

struct MacPlaylistColumnHeading: View {
    let title: String
    let resizeLabel: String
    let alignment: Alignment
    let isResizing: Bool
    let adjustWidth: (CGFloat) -> Void

    @State private var width: CGFloat = 0

    var body: some View {
        Text(title)
            .lineLimit(1)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: alignment)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(isResizing ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 1, height: 14)
                    .frame(width: 12, height: 24)
                    .offset(x: -12)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityHint(resizeLabel)
            .accessibilityValue(Double(width).formatted(.number.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: adjustWidth(width + 12)
                case .decrement: adjustWidth(width - 12)
                @unknown default: break
                }
            }
    }
}

/// Receives a resize press before the list can start a range selection.
struct MacPlaylistHeaderMouseArea: NSViewRepresentable {
    let columns: MacPlaylistColumns
    let isActive: Bool
    let titles: [MacPlaylistColumn: String]
    let resetTitle: String
    let resize: (MacPlaylistColumn, CGFloat?, Bool) -> Void
    let setVisibility: (MacPlaylistColumn, Bool) -> Void
    let reset: () -> Void

    func makeNSView(context: Context) -> MouseArea {
        MouseArea(frame: .zero)
    }

    func updateNSView(_ view: MouseArea, context: Context) {
        view.titles = titles
        view.resetTitle = resetTitle
        view.resize = resize
        view.setVisibility = setVisibility
        view.reset = reset
        view.update(columns: columns, isActive: isActive)
    }

    static func dismantleNSView(_ view: MouseArea, coordinator: ()) {
        view.detach()
    }

    final class MouseArea: NSView {
        var titles: [MacPlaylistColumn: String] = [:]
        var resetTitle = ""
        var resize: ((MacPlaylistColumn, CGFloat?, Bool) -> Void)?
        var setVisibility: ((MacPlaylistColumn, Bool) -> Void)?
        var reset: (() -> Void)?

        private struct Drag {
            let grip: MacPlaylistColumns.ResizeGrip
            let originX: CGFloat
            var hasMoved = false
        }

        private var columns: MacPlaylistColumns?
        private var isActive = false
        private var monitor: Any?
        private var drag: Drag?

        private var grips: [MacPlaylistColumns.ResizeGrip] {
            // Match the rows' reserved menu space at the trailing edge.
            let trackWidth = max(0, bounds.width - AppMetrics.iconButton - 4)
            let trackBounds = CGRect(x: bounds.minX, y: bounds.minY, width: trackWidth, height: bounds.height)
            return columns?.resizeGrips(in: trackBounds) ?? []
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { detach() }
            else { installMonitor() }
        }

        override func setFrameSize(_ newSize: NSSize) {
            let changed = frame.size != newSize
            super.setFrameSize(newSize)
            if changed { window?.invalidateCursorRects(for: self) }
        }

        override func resetCursorRects() {
            super.resetCursorRects()
            guard isActive else { return }
            for grip in grips {
                let rect = grip.rect.intersection(visibleRect)
                if !rect.isEmpty { addCursorRect(rect, cursor: .columnResize) }
            }
        }

        func update(columns: MacPlaylistColumns, isActive: Bool) {
            guard columns != self.columns || isActive != self.isActive else { return }
            self.columns = columns
            self.isActive = isActive
            if !isActive { cancelDrag() }
            window?.invalidateCursorRects(for: self)
        }

        private func installMonitor() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown]
            ) { [weak self] event in
                // AppKit delivers local monitors on the main thread.
                nonisolated(unsafe) let mouseEvent = event
                let handled = MainActor.assumeIsolated { self?.handle(mouseEvent) == true }
                return handled ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            cancelDrag()
        }

        private func handle(_ event: NSEvent) -> Bool {
            guard let window else { return false }
            if let drag, event.type == .leftMouseDragged || event.type == .leftMouseUp {
                guard isActive, !isHiddenOrHasHiddenAncestor else {
                    cancelDrag()
                    return false
                }
                let location = event.window === window
                    ? event.locationInWindow : window.convertPoint(fromScreen: NSEvent.mouseLocation)
                let finished = event.type == .leftMouseUp
                if finished { self.drag = nil }
                else { self.drag?.hasMoved = true }
                if !finished || drag.hasMoved {
                    // The metadata column grows toward its leading edge.
                    resize?(drag.grip.column, drag.grip.width + drag.originX - location.x, finished)
                }
                return true
            }
            if event.type == .leftMouseDown { cancelDrag() }

            let point = convert(event.locationInWindow, from: nil)
            guard isActive, event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                  !isHiddenOrHasHiddenAncestor, window.contentLayoutRect.contains(event.locationInWindow),
                  visibleRect.contains(point), isExposed(at: event.locationInWindow, in: window)
            else { return false }

            if event.type == .rightMouseDown ||
                (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
                showMenu(for: event)
                return true
            }
            guard event.type == .leftMouseDown,
                  let grip = grips.first(where: { $0.rect.contains(point) })
            else { return false }
            drag = Drag(grip: grip, originX: event.locationInWindow.x)
            return true
        }

        private func isExposed(at locationInWindow: NSPoint, in window: NSWindow) -> Bool {
            guard let contentView = window.contentView else { return false }
            let container = enclosingScrollView ?? superview ?? self
            let point = contentView.superview?.convert(locationInWindow, from: nil) ?? locationInWindow
            guard let hit = contentView.hitTest(point) else { return false }
            return hit.isDescendant(of: container)
        }

        private func cancelDrag() {
            guard let drag else { return }
            self.drag = nil
            if drag.hasMoved {
                let column = drag.grip.column
                Task { @MainActor [resize] in resize?(column, nil, false) }
            }
        }

        private func showMenu(for event: NSEvent) {
            let menu = NSMenu()
            for column in MacPlaylistColumn.allCases {
                guard let title = titles[column] else { continue }
                let item = NSMenuItem(title: title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = column.rawValue
                item.state = columns?.visible.contains(column) == true ? .on : .off
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let resetItem = NSMenuItem(title: resetTitle, action: #selector(resetColumns), keyEquivalent: "")
            resetItem.target = self
            menu.addItem(resetItem)
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func toggleColumn(_ item: NSMenuItem) {
            guard let key = item.representedObject as? String, let column = MacPlaylistColumn(rawValue: key) else { return }
            setVisibility?(column, item.state != .on)
        }

        @objc private func resetColumns() { reset?() }
    }
}
