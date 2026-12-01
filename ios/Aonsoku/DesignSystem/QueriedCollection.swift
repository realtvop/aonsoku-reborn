import AonsokuKit
import Perception
import SwiftUI

/// The list a page shows and the query it was loaded for. The page owns it,
/// so that its bar can act on what is listed.
@MainActor
@Perceptible
final class QueriedList<Query: Hashable & Sendable, Item: Identifiable & Sendable> {
    private(set) var collection: PagedCollection<Item>?
    private(set) var query: Query?

    init() {}

    func show(_ collection: PagedCollection<Item>, for query: Query) {
        self.query = query
        self.collection = collection
    }
}

/// Loads the paged list for `query` into `list` and replaces it when the
/// query changes. The current results stay on screen until the new query's
/// first page arrives, so typing or changing a filter never flashes an empty
/// list; `content` gets the query they are for. Returning to the page keeps
/// the loaded list. When a library sync finishes, a list still on its first
/// page reloads; a longer one keeps its place.
struct QueriedCollection<Query: Hashable & Sendable, Item: Identifiable & Sendable, Content: View>: View {
    let list: QueriedList<Query, Item>
    let query: Query
    var pageSize = 100
    /// Waits this long after a change before loading, for search fields.
    var debounce: Duration = .zero
    let fetch: @Sendable (LibraryRepository, Query, _ offset: Int, _ limit: Int) async throws -> LibraryPage<Item>
    @ViewBuilder let content: (PagedCollection<Item>, Query) -> Content

    @Environment(AppModel.self) private var app
    @Environment(LibrarySyncStore.self) private var sync

    var body: some View {
        WithPerceptionTracking {
            Group {
                if let collection = list.collection, let shownQuery = list.query {
                    content(collection, shownQuery)
                } else {
                    LoadingStateView()
                }
            }
            .task(id: query) { await load() }
            .appOnChange(of: sync.revision) {
                guard let collection = list.collection, collection.items.count <= collection.pageSize else { return }
                collection.reload()
            }
        }
    }

    private func load() async {
        guard list.collection == nil || query != list.query else { return }
        let repository = app.repository
        let query = query
        let fetch = fetch
        let next = PagedCollection<Item>(pageSize: pageSize) { offset, limit in
            try await fetch(repository, query, offset, limit)
        }
        guard list.collection != nil else {
            list.show(next, for: query)
            next.loadIfNeeded()
            return
        }
        if debounce > .zero {
            try? await Task.sleep(for: debounce)
        }
        guard !Task.isCancelled else { return }
        await next.refresh()
        guard !Task.isCancelled else { return }
        list.show(next, for: query)
    }
}

extension View {
    /// Reloads `collection` when `value` changes while it is still on its
    /// first page, so a like or unlike shows without losing a deep scroll
    /// position.
    func reloadsOnChange<Value: Equatable, Item: Identifiable & Sendable>(
        of value: Value,
        _ collection: PagedCollection<Item>
    ) -> some View {
        appOnChange(of: value) {
            guard collection.items.count <= collection.pageSize else { return }
            collection.reload()
        }
    }
}
