import AonsokuKit
import Perception
import SwiftUI

// MARK: - Grouping

/// A list ordered by name, cut up by first letter: each letter's heading and
/// then its items, as many of them to a row as there are columns. A list that
/// is not grouped has the rows of its items alone.
struct LetteredRows<Item: Identifiable> {
    enum Row: Identifiable {
        case letter(String)
        /// The items side by side in a row, at their positions in the list.
        /// `isFirst` and `isLast` are about the group.
        case items(ArraySlice<Item>, isFirst: Bool, isLast: Bool)

        enum ID: Hashable {
            case letter(String)
            case item(Item.ID)
        }

        var id: ID {
            switch self {
            case let .letter(letter): .letter(letter)
            case let .items(items, _, _): .item(items[items.startIndex].id)
            }
        }
    }

    private struct Group {
        let letter: String
        var range: Range<Int>
    }

    let rows: [Row]
    /// The letters in the list's order; empty when it is not grouped.
    let letters: [String]

    /// Groups `items` by the letter of `name`, unless that is nil or the list
    /// does not go by it. `isComplete` is false while more items can follow.
    init(items: [Item], by name: KeyPath<Item, String>?, columns: Int, isComplete: Bool) {
        let columns = max(columns, 1)
        let groups = name.flatMap { Self.groups(of: items, by: $0) } ?? []
        var rows: [Row] = []

        func append(_ range: Range<Int>, endsGroup: Bool) {
            var start = range.lowerBound
            while start < range.upperBound {
                let end = min(start + columns, range.upperBound)
                rows.append(
                    .items(
                        items[start..<end],
                        isFirst: start == range.lowerBound,
                        isLast: endsGroup && end == range.upperBound
                    )
                )
                start = end
            }
        }

        if groups.isEmpty {
            append(0..<items.count, endsGroup: isComplete)
        } else {
            for group in groups {
                rows.append(.letter(group.letter))
                append(group.range, endsGroup: true)
            }
        }
        self.rows = rows
        letters = groups.map { $0.letter }
    }

    /// Cuts the list where the letter changes. Nil when a letter comes back
    /// later, as in an order of the server's own.
    private static func groups(
        of items: [Item],
        by name: KeyPath<Item, String>
    ) -> [Group]? {
        var groups: [Group] = []
        var letters = Set<String>()
        for (position, item) in items.enumerated() {
            let letter = LibraryIndex.letter(for: item[keyPath: name])
            if let last = groups.last, last.letter == letter {
                groups[groups.count - 1].range = last.range.lowerBound..<(position + 1)
            } else {
                guard letters.insert(letter).inserted else { return nil }
                groups.append(Group(letter: letter, range: position..<(position + 1)))
            }
        }
        return groups
    }
}

/// Keeps the rows of a page's list until the list changes.
@MainActor
final class LetteredRowsCache<Item: Identifiable & Sendable> {
    private weak var collection: PagedCollection<Item>?
    private var revision = -1
    private var name: KeyPath<Item, String>?
    private var columns = 0
    private var isComplete = false
    private var value = LetteredRows<Item>(items: [], by: nil, columns: 1, isComplete: true)

    init() {}

    /// The rows of `collection`, grouped once all of it is loaded.
    func rows(
        of collection: PagedCollection<Item>,
        by name: KeyPath<Item, String>?,
        columns: Int = 1
    ) -> LetteredRows<Item> {
        let revision = collection.revision
        let isComplete = !collection.hasMore
        let name = isComplete ? name : nil
        if collection !== self.collection || revision != self.revision || name != self.name
            || columns != self.columns || isComplete != self.isComplete
        {
            self.collection = collection
            self.revision = revision
            self.name = name
            self.columns = columns
            self.isComplete = isComplete
            value = LetteredRows(items: collection.items, by: name, columns: columns, isComplete: isComplete)
        }
        return value
    }
}

// MARK: - Headings

/// The letter above its items.
struct LetterHeading: View {
    let letter: String

    var body: some View {
        WithPerceptionTracking {
            Text(letter)
                .displayFont(.inline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        }
    }
}

/// The letter as a row of a plain list.
struct LetterHeadingRow: View {
    let letter: String

    var body: some View {
        WithPerceptionTracking {
            LetterHeading(letter: letter)
                .padding(.top, 8)
                .compactRowInsets(vertical: 4)
                .listRowSeparator(.hidden)
                .themedRow(plain: true)
        }
    }
}

// MARK: - Index

extension EnvironmentValues {
    /// What a list's rows leave free at their end for the letter index.
    @Entry var letterIndexInset: CGFloat = 0
}

extension View {
    /// The letters at the edge of a list, which scroll it to their headings.
    func letterIndex<Item: Identifiable>(_ rows: LetteredRows<Item>) -> some View {
        modifier(LetterIndex<Item>(letters: rows.letters))
    }
}

private struct LetterIndex<Item: Identifiable>: ViewModifier {
    let letters: [String]

    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            // The margin of a wide page is room enough.
            let inset: CGFloat = letters.isEmpty || sizeClass == .regular ? 0 : 16
            ScrollViewReader { proxy in
                WithPerceptionTracking {
                    content
                        .environment(\.letterIndexInset, inset)
                        .scrollIndicators(letters.isEmpty ? .automatic : .hidden)
                        .overlay(alignment: .trailing) {
                            WithPerceptionTracking {
                                if letters.count > 1 {
                                    LetterIndexBar(letters: letters) { letter in
                                        proxy.scrollTo(LetteredRows<Item>.Row.ID.letter(letter), anchor: .top)
                                    }
                                }
                            }
                        }
                }
            }
        }
    }
}

/// The index itself: letters to tap or slide along, with a dot for the ones
/// left out where they do not all fit.
struct LetterIndexBar: View {
    static let width: CGFloat = 24

    let letters: [String]
    let select: (String) -> Void

    @State private var position = 0
    @State private var isDragging = false

    @Environment(Localizer.self) private var t

    private static let lineHeight: CGFloat = 14

    var body: some View {
        WithPerceptionTracking {
            GeometryReader { geometry in
                WithPerceptionTracking {
                    let labels = Self.labels(
                        for: letters,
                        lines: Int(geometry.size.height / Self.lineHeight)
                    )
                    VStack(spacing: 0) {
                        ForEach(Array(labels.enumerated()), id: \.offset) { _, label in
                            Text(label)
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: Self.width, height: Self.lineHeight)
                        }
                    }
                    .foregroundStyle(.tint)
                    .contentShape(.rect)
                    .gesture(drag(height: CGFloat(labels.count) * Self.lineHeight))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(width: Self.width)
            .haptic(.selection, trigger: position)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(t("native.library.index"))
            .accessibilityValue(letters.indices.contains(position) ? letters[position] : "")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: go(to: position + 1)
                case .decrement: go(to: position - 1)
                @unknown default: break
                }
            }
        }
    }

    private func drag(height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard height > 0 else { return }
                let line = Int(value.location.y / height * CGFloat(letters.count))
                let letter = min(max(line, 0), letters.count - 1)
                // A new touch scrolls back to the letter it is on.
                guard !isDragging || letter != position else { return }
                isDragging = true
                go(to: letter)
            }
            .onEnded { _ in
                isDragging = false
            }
    }

    private func go(to letter: Int) {
        guard letters.indices.contains(letter) else { return }
        position = letter
        select(letters[letter])
    }

    private static func labels(for letters: [String], lines: Int) -> [String] {
        guard letters.count > lines else { return letters }
        guard lines >= 3 else { return [] }
        let shown = (lines + 1) / 2
        var labels: [String] = []
        for label in 0..<shown {
            if label > 0 { labels.append("•") }
            labels.append(letters[label * (letters.count - 1) / (shown - 1)])
        }
        return labels
    }
}

// MARK: - Grid

/// Tiles under the headings of their letters, in lazy rows, so that the index
/// can scroll to a heading that is not on screen.
struct LetteredTileGrid<Item: Identifiable, Tile: View>: View {
    let rows: LetteredRows<Item>
    let columns: Int
    @ViewBuilder let tile: (Item) -> Tile

    static var spacing: CGFloat { 16 }

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            let margin = Layout.margin(sizeClass)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows.rows) { row in
                    WithPerceptionTracking {
                        switch row {
                        case let .letter(letter):
                            LetterHeading(letter: letter)
                                .padding(.bottom, 12)
                        case let .items(items, _, _):
                            HStack(alignment: .top, spacing: Self.spacing) {
                                ForEach(Array(items)) { item in
                                    WithPerceptionTracking {
                                        tile(item)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                ForEach(items.count..<max(columns, items.count), id: \.self) { _ in
                                    Color.clear
                                        .frame(maxWidth: .infinity, maxHeight: 0)
                                }
                            }
                            .padding(.bottom, 24)
                        }
                    }
                }
            }
            .padding(.leading, margin)
            .padding(.trailing, max(margin, LetterIndexBar.width))
        }
    }
}
