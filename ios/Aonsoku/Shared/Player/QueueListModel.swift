import AonsokuKit
import CoreGraphics
import Foundation

// The full player's queue as one list, without UIKit or AppKit: the
// listening history, the songs the user queued and the rest of the album or
// playlist, with their headers and notes, and what a selection of its rows
// stands for.

/// A row of the queue list, as its selection tag.
nonisolated enum QueueListRowID: Hashable, Sendable {
    /// Index in the listening history, most recent first.
    case history(Int)
    /// A `QueueEntry.id`.
    case entry(String)
}

nonisolated enum QueueListSectionKind: Hashable, Sendable {
    /// What played before, oldest first, ending right above what plays now.
    case history
    /// Songs the user added with Play Next or Add to Queue.
    case user
    /// The rest of the album, playlist or other list playback came from.
    case context

    /// The queue tier the section's rows move within; the history has none.
    var tier: QueueTier? {
        switch self {
        case .history: nil
        case .user: .user
        case .context: .context
        }
    }

    /// The header's title key.
    var titleKey: String {
        switch self {
        case .history: "fullscreen.queueHistory"
        case .user: "fullscreen.queue"
        case .context: "fullscreen.queueContinue"
        }
    }

    /// History and the user's queue have Clear; the context has the source.
    var hasClear: Bool { self != .context }
}

/// What the list notes after its rows.
nonisolated enum QueueListNote: Hashable, Sendable {
    case empty
    case repeating(one: Bool)
    case shuffling

    var titleKey: String {
        switch self {
        case .empty: "fullscreen.emptyQueue"
        case .repeating: "fullscreen.queueRepeating"
        case .shuffling: "fullscreen.queueShuffling"
        }
    }

    var symbol: String? {
        switch self {
        case .empty: nil
        case let .repeating(one): one ? "repeat.1" : "repeat"
        case .shuffling: "shuffle"
        }
    }
}

/// A song row of the queue list.
nonisolated struct QueueListRow: Equatable, Sendable {
    let id: QueueListRowID
    let song: Song
    let section: QueueListSectionKind
    /// The row's place within its section.
    let position: Int
    /// The queue entry, for queued rows.
    let entry: QueueEntry?

    /// Queued rows move within their section; history rows do not.
    var isMovable: Bool { entry != nil }
}

/// A chosen row, resolved against the list it was chosen in.
nonisolated enum QueueListChoice: Equatable, Sendable {
    case history(index: Int, song: Song)
    case entry(QueueEntry)

    var song: Song {
        switch self {
        case let .history(_, song): song
        case let .entry(entry): entry.song
        }
    }

    var isEntry: Bool {
        if case .entry = self { return true }
        return false
    }
}

/// The queue list's items in order.
nonisolated struct QueueListModel: Equatable, Sendable {
    nonisolated enum Item: Equatable, Sendable {
        case header(QueueListSectionKind)
        case song(QueueListRow)
        /// Where the list opens: right above the queue's first header.
        case openingAnchor
        case note(QueueListNote)
        /// Room after the rows, so a short queue still opens at the anchor.
        case endSpacer
    }

    static let empty = QueueListModel(items: [], sourceName: nil, remainingCount: 0, currentId: nil)

    let items: [Item]
    /// The album or playlist the context section continues.
    let sourceName: String?
    /// Rows after what plays now.
    let remainingCount: Int
    /// What plays now, whose change sends the list back to its opening.
    let currentId: String?

    private init(items: [Item], sourceName: String?, remainingCount: Int, currentId: String?) {
        self.items = items
        self.sourceName = sourceName
        self.remainingCount = remainingCount
        self.currentId = currentId
    }

    /// `history` is most recent first; `showsModeNotes` adds Repeat and
    /// Shuffle as notes, where no mode buttons are beside the list.
    init(
        queue: PlayerQueue,
        history: [Song],
        repeatMode: AudioRepeatMode,
        isShuffleActive: Bool,
        showsModeNotes: Bool
    ) {
        var items: [Item] = []
        if !history.isEmpty {
            items.append(.header(.history))
            for (position, element) in history.enumerated().reversed().enumerated() {
                items.append(.song(QueueListRow(
                    id: .history(element.offset), song: element.element,
                    section: .history, position: position, entry: nil
                )))
            }
        }
        items.append(.openingAnchor)
        if !queue.userQueue.isEmpty {
            items.append(.header(.user))
            for (position, entry) in queue.userQueue.enumerated() {
                items.append(.song(QueueListRow(
                    id: .entry(entry.id), song: entry.song, section: .user, position: position, entry: entry
                )))
            }
        }
        if !queue.upNext.isEmpty || queue.userQueue.isEmpty {
            items.append(.header(.context))
            for (position, entry) in queue.upNext.enumerated() {
                items.append(.song(QueueListRow(
                    id: .entry(entry.id), song: entry.song, section: .context, position: position, entry: entry
                )))
            }
        }
        if queue.remainingCount == 0 { items.append(.note(.empty)) }
        if showsModeNotes, repeatMode != .off { items.append(.note(.repeating(one: repeatMode == .one))) }
        if showsModeNotes, isShuffleActive { items.append(.note(.shuffling)) }
        items.append(.endSpacer)
        self.init(
            items: items, sourceName: queue.sourceName,
            remainingCount: queue.remainingCount, currentId: queue.current?.id
        )
    }

    var openingIndex: Int? {
        items.firstIndex(of: .openingAnchor)
    }

    func row(at index: Int) -> QueueListRow? {
        guard items.indices.contains(index), case let .song(row) = items[index] else { return nil }
        return row
    }

    func index(of id: QueueListRowID) -> Int? {
        items.firstIndex { item in
            if case let .song(row) = item { return row.id == id }
            return false
        }
    }

    /// The rows of `ids` that are in this list, in its order.
    func resolve(_ ids: Set<QueueListRowID>) -> [QueueListChoice] {
        items.compactMap { item -> QueueListChoice? in
            guard case let .song(row) = item, ids.contains(row.id) else { return nil }
            if let entry = row.entry { return .entry(entry) }
            if case let .history(index) = row.id { return .history(index: index, song: row.song) }
            return nil
        }
    }

    /// The queue rows of `ids`: what stays selected after the queue changed.
    func keptSelection(_ ids: Set<QueueListRowID>) -> Set<QueueListRowID> {
        ids.filter { id in
            guard case .entry = id else { return false }
            return index(of: id) != nil
        }
    }

    // MARK: Moving

    /// A drop of the rows at `rows` above the item at `destination` moves
    /// them within their section, or does nothing across sections or for
    /// history rows: the tier, the rows' places in it and the place before
    /// which they go, as `Array.move(fromOffsets:toOffset:)` takes them.
    func move(rows: [Int], to destination: Int) -> (tier: QueueTier, source: IndexSet, destination: Int)? {
        let moved = rows.compactMap(row(at:))
        guard let section = moved.first?.section, let tier = section.tier,
              moved.allSatisfy({ $0.section == section }),
              let target = dropPosition(destination, in: section) else { return nil }
        return (tier, IndexSet(moved.map(\.position)), target)
    }

    /// Whether rows of `section` may drop above the item at `destination`.
    func acceptsDrop(of section: QueueListSectionKind, at destination: Int) -> Bool {
        section.tier != nil && dropPosition(destination, in: section) != nil
    }

    /// The place in `section` a drop above the item at `destination` stands
    /// for: above one of its rows, or right after its last.
    private func dropPosition(_ destination: Int, in section: QueueListSectionKind) -> Int? {
        let indices = items.indices.filter { index in
            if case let .song(row) = items[index] { return row.section == section }
            return false
        }
        guard let first = indices.first, let last = indices.last else { return nil }
        guard destination >= first, destination <= last + 1 else { return nil }
        return destination - first
    }

    // MARK: Opening

    /// The room after the rows that lets a short queue open at the anchor
    /// in a viewport `height` high.
    func endSpacerHeight(viewport height: CGFloat, rowHeight: CGFloat, headerHeight: CGFloat = 44) -> CGFloat {
        max(height - headerHeight - CGFloat(remainingCount) * rowHeight, 0)
    }
}

/// Whether the queue list goes back to what plays next when the song
/// changes: not once the user has scrolled it or selected rows, which keep
/// their place as in other lists, unless a row of it was played.
nonisolated struct QueueListPlace: Equatable, Sendable {
    /// A row of the list was played.
    var isJumping = false
    /// The user scrolled the list since it was last placed.
    var isScrolled = false
    /// The list has been placed at its opening once.
    var isPositioned = false

    func followsPlayback(hasSelection: Bool) -> Bool {
        !isPositioned || isJumping || !(isScrolled || hasSelection)
    }

    mutating func notePositioned() {
        isPositioned = true
        isScrolled = false
        isJumping = false
    }
}
