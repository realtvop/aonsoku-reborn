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
    let updateWidth: (_ width: CGFloat?, _ commit: Bool) -> Void

    @State private var width: CGFloat = 0
    @State private var dragStart: CGFloat?
    @GestureState private var isDragging = false

    var body: some View {
        Text(title)
            .lineLimit(1)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: alignment)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(isDragging ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
                    .frame(width: 1, height: 14)
                    .frame(width: 12, height: 24)
                    .contentShape(.rect)
                    .pointerStyle(.columnResize)
                    .help(resizeLabel)
                    .accessibilityLabel(resizeLabel)
                    .accessibilityValue(Double(width).formatted(.number.precision(.fractionLength(0))))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: updateWidth(width + 12, true)
                        case .decrement: updateWidth(width - 12, true)
                        @unknown default: break
                        }
                    }
                    .gesture(drag)
                    .offset(x: -12)
            }
            .onChange(of: isDragging) { _, active in
                guard !active else { return }
                Task { @MainActor in
                    if !isDragging { cancelDrag() }
                }
            }
            .onDisappear { cancelDrag() }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .updating($isDragging) { _, active, _ in active = true }
            .onChanged { value in
                let start = dragStart ?? width
                dragStart = start
                // The title takes the remaining space. A metadata track grows
                // toward its leading edge, under the resize handle.
                updateWidth(start - value.translation.width, false)
            }
            .onEnded { value in
                if let start = dragStart {
                    updateWidth(start - value.translation.width, true)
                }
                dragStart = nil
            }
    }

    private func cancelDrag() {
        guard dragStart != nil else { return }
        dragStart = nil
        updateWidth(nil, false)
    }
}
