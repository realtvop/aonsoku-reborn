import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

// MARK: - Path bar

/// The folders from the music folder down to `path`, the last one current;
/// a tap on another opens it. It scrolls sideways, kept at its end.
struct CompanionPathBar: View {
    let path: String
    let open: (String) -> Void

    @Environment(Localizer.self) private var t
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.themeContext) private var theme

    struct Crumb: Identifiable {
        let path: String
        let name: String

        var id: String { path }
    }

    var body: some View {
        WithPerceptionTracking {
            let crumbs = Self.crumbs(path, root: t("companion.files.root"))
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        ForEach(crumbs) { crumb in
                            WithPerceptionTracking {
                                HStack(spacing: 0) {
                                    if !crumb.path.isEmpty {
                                        Image(systemName: "chevron.forward")
                                            .font(.caption2.weight(.semibold))
                                            .themeForeground(.mutedForeground, opacity: 0.6)
                                            .accessibilityHidden(true)
                                    }
                                    crumbView(crumb, isCurrent: crumb.path == path)
                                }
                                .id(crumb.path)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .appHorizontalScrollMargins(Layout.margin(sizeClass))
                .onAppear { proxy.scrollTo(path, anchor: .trailing) }
                .appOnChange(of: path) {
                    withAnimation(.smooth(duration: 0.25)) { proxy.scrollTo(path, anchor: .trailing) }
                }
            }
        }
    }

    static func crumbs(_ path: String, root: String) -> [Crumb] {
        var crumbs = [Crumb(path: "", name: root)]
        var current = ""
        for segment in path.split(separator: "/") {
            current = current.isEmpty ? String(segment) : "\(current)/\(segment)"
            crumbs.append(Crumb(path: current, name: String(segment)))
        }
        return crumbs
    }

    @ViewBuilder
    private func crumbView(_ crumb: Crumb, isCurrent: Bool) -> some View {
        let label = HStack(spacing: 5) {
            if crumb.path.isEmpty {
                Image(systemName: "music.note.house")
            }
            Text(crumb.name)
                .lineLimit(1)
        }
        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
        .foregroundStyle(isCurrent ? Color.primary : theme.palette.mutedForeground)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            if isCurrent {
                Capsule().themeFill(.muted)
            }
        }
        .frame(minHeight: AppMetrics.rowHeight)
        .contentShape(.rect)
        if isCurrent {
            label
                .accessibilityAddTraits([.isHeader, .isSelected])
        } else {
            Button { open(crumb.path) } label: {
                label
                    .contentShape(.hoverEffect, Capsule())
            }
            .buttonStyle(.touchFeedback)
            .hoverEffect(.highlight)
            .appLinkPointer()
            .help(crumb.name)
        }
    }
}

/// The path bar for the navigation bar, beside Back: the last folders down
/// to `path`, the current one marked, and the folders above them in a menu.
/// It sizes itself to its crumbs, each name cut short past `nameWidth`.
struct CompanionPathCrumbs: View {
    let path: String
    let open: (String) -> Void
    /// How many folders show, the current one included.
    var shown = 3
    var nameWidth: CGFloat = 180

    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme

    var body: some View {
        WithPerceptionTracking {
            let crumbs = CompanionPathBar.crumbs(path, root: t("companion.files.root"))
            let hidden = crumbs.dropLast(shown)
            HStack(spacing: 0) {
                if !hidden.isEmpty {
                    Menu {
                        ForEach(hidden.reversed()) { crumb in
                            Button { open(crumb.path) } label: {
                                Label(crumb.name, systemImage: crumb.path.isEmpty ? "music.note.house" : "folder")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.palette.mutedForeground)
                            .frame(width: 32, height: AppMetrics.rowHeight)
                            .contentShape(.rect)
                    }
                    .menuIndicator(.hidden)
                    .accessibilityLabel(t("native.companion.files.enclosingFolder"))
                    .help(t("native.companion.files.enclosingFolder"))
                }
                ForEach(Array(crumbs.suffix(shown).enumerated()), id: \.element.path) { index, crumb in
                    WithPerceptionTracking {
                        HStack(spacing: 0) {
                            if index > 0 || !hidden.isEmpty {
                                Image(systemName: "chevron.forward")
                                    .font(.caption2.weight(.semibold))
                                    .themeForeground(.mutedForeground, opacity: 0.6)
                                    .accessibilityHidden(true)
                            }
                            crumbView(crumb, isCurrent: crumb.path == path)
                        }
                    }
                }
            }
            .fixedSize()
        }
    }

    @ViewBuilder
    private func crumbView(_ crumb: CompanionPathBar.Crumb, isCurrent: Bool) -> some View {
        let label = HStack(spacing: 5) {
            if crumb.path.isEmpty {
                Image(systemName: "music.note.house")
            }
            WidthCap(width: nameWidth) {
                Text(crumb.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
        .foregroundStyle(isCurrent ? Color.primary : theme.palette.mutedForeground)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background {
            if isCurrent {
                Capsule().themeFill(.muted)
            }
        }
        .frame(minHeight: AppMetrics.rowHeight)
        .contentShape(.rect)
        if isCurrent {
            label
                .accessibilityAddTraits([.isHeader, .isSelected])
        } else {
            Button { open(crumb.path) } label: {
                label
                    .contentShape(.hoverEffect, Capsule())
            }
            .buttonStyle(.touchFeedback)
            .hoverEffect(.highlight)
            .appLinkPointer()
            .help(crumb.name)
        }
    }
}

/// Offers its content at most `width`, even where the container offers
/// none (a bar item sized to its content), so a long name is cut short.
private struct WidthCap: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let offered = min(proposal.width ?? width, width)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: offered, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

// MARK: - Progress

/// Entries moved or moved to the trash one after another.
struct CompanionFileOperation: Equatable {
    enum Kind {
        case move
        case trash
    }

    let kind: Kind
    let total: Int
    var done = 0
}

/// How far a move or a trip to the trash has come, in a capsule.
struct CompanionFileProgress: View {
    let operation: CompanionFileOperation

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let total = max(operation.total, 1)
            HStack(spacing: 10) {
                ProgressRing(progress: Double(operation.done) / Double(total), diameter: 18)
                    .foregroundStyle(.tint)
                Text(t(
                    operation.kind == .move
                        ? "native.companion.files.progressMove" : "native.companion.files.progressTrash",
                    ["current": min(operation.done + 1, total).formatted(), "total": total.formatted()]
                ))
                .font(.footnote.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
                .appNumericTransition()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .appGlass(in: .capsule)
            .frame(minHeight: AppMetrics.rowHeight)
            .animation(.smooth(duration: 0.2), value: operation.done)
        }
    }
}

// MARK: - Folder picker

/// Chooses where entries move: the music folder's folders, browsed from
/// the one open, and new folders made on the way, which the server creates
/// as the entries move into them. A folder that moves, and what is in it,
/// cannot be chosen.
struct CompanionMoveSheet: View {
    let entries: [CompanionLibraryEntry]
    let move: (String) -> Void

    @State private var path: String
    /// Folders made here, which exist once something moves into them.
    @State private var created: Set<String> = []
    @State private var isNaming = false
    @State private var name = ""

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    init(entries: [CompanionLibraryEntry], start: String, move: @escaping (String) -> Void) {
        self.entries = entries
        self.move = move
        _path = State(initialValue: start)
    }

    private struct Folder: Identifiable {
        let path: String
        let name: String

        var id: String { path }
    }

    var body: some View {
        WithPerceptionTracking {
            AppEditorStack {
                WithPerceptionTracking {
                    content
                        .navigationTitle(t("companion.files.move"))
                        .appTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                WithPerceptionTracking { AppCancelButton { dismiss() } }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                WithPerceptionTracking {
                                    AppSaveButton(title: t("native.companion.files.moveHere"), action: confirm)
                                        .disabled(!canMove)
                                }
                            }
                        }
                        .alert(t("native.companion.files.newFolder"), isPresented: $isNaming) {
                            TextField(t("table.columns.name"), text: $name)
                                .appAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button(t("native.companion.files.newFolder"), action: create)
                            Button(t("generic.cancel"), role: .cancel) {}
                        }
                }
            }
            .frame(minWidth: 320, idealWidth: 480, minHeight: 400, idealHeight: 560)
            .task(id: path) {
                guard !created.contains(path) else { return }
                await companion.loadFolder(CompanionFolderQuery(path: path))
            }
        }
    }

    private var content: some View {
        let load = companion.folder(CompanionFolderQuery(path: path))
        let folders = folders(load)
        return List {
            CompanionPathBar(path: path) { path = $0 }
                .companionListBlock(top: 0, bottom: 4)
            Button {
                name = t("native.companion.files.newFolder")
                isNaming = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "folder.badge.plus")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .frame(width: AppMetrics.rowArtwork(mobileSize: 36))
                    Text(t("native.companion.files.newFolder"))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.tint)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: AppMetrics.rowHeight)
                .contentShape(.rect)
            }
            .buttonStyle(.touchFeedback)
            .disabled(isBlocked(path))
            .listRowSeparator(.hidden)
            .compactRowInsets(vertical: 2)
            .themedRow(plain: true)
            if load.value == nil, load.failure == nil, !created.contains(path) {
                CompanionSkeleton(kind: .rows(6))
                    .companionListBlock()
            }
            ForEach(folders) { folder in
                WithPerceptionTracking { row(folder) }
            }
            if folders.isEmpty, load.value != nil || created.contains(path) {
                Text(t("native.companion.files.noFolders"))
                    .font(.footnote)
                    .themeForeground(.mutedForeground)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .companionListBlock()
            }
        }
        .appPlainListStyle()
        .themedBackground()
        .overlay {
            if load.value == nil, let failure = load.failure, !created.contains(path) {
                ErrorStateView(message: failure.message(t)) {
                    Task { await companion.loadFolder(CompanionFolderQuery(path: path)) }
                }
            }
        }
    }

    private func row(_ folder: Folder) -> some View {
        let isBlocked = isBlocked(folder.path)
        return Button {
            path = folder.path
        } label: {
            HStack(spacing: 12) {
                CompanionFileIcon(kind: .folder, side: AppMetrics.rowArtwork(mobileSize: 36))
                Text(folder.name)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .themeForeground(.mutedForeground, opacity: 0.7)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: AppMetrics.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.touchFeedback)
        .disabled(isBlocked)
        .opacity(isBlocked ? 0.4 : 1)
        .listRowSeparator(.hidden)
        .compactRowInsets(vertical: 2)
        .themedRow(plain: true)
    }

    /// The folders in the one open, with those made here, by name.
    private func folders(_ load: CompanionLoad<CompanionLibraryListing>) -> [Folder] {
        var folders = (load.value?.rpcEntries ?? []).filter(\.isFolder).map { Folder(path: $0.path, name: $0.rpcName) }
        let known = Set(folders.map(\.path))
        for made in created where (made as NSString).deletingLastPathComponent == path && !known.contains(made) {
            folders.append(Folder(path: made, name: (made as NSString).lastPathComponent))
        }
        return folders.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// A folder that moves, or one inside it.
    private func isBlocked(_ folder: String) -> Bool {
        entries.contains { $0.isFolder && (folder == $0.path || folder.hasPrefix("\($0.path)/")) }
    }

    /// Something has to go somewhere else.
    private var canMove: Bool {
        !isBlocked(path) && entries.contains { $0.parentPath != path }
    }

    private func create() {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        guard CompanionFilesView.isValidName(name) else {
            toasts.show(.key("native.companion.files.invalidName"), style: .error)
            return
        }
        let made = path.isEmpty ? name : "\(path)/\(name)"
        let listing = companion.folder(CompanionFolderQuery(path: path)).value?.rpcEntries ?? []
        if let existing = listing.first(where: { $0.rpcName == name }), !existing.isFolder {
            toasts.show(.text(t("native.companion.files.exists", ["name": name])), style: .error)
            return
        }
        if !listing.contains(where: { $0.path == made }) { created.insert(made) }
        path = made
    }

    private func confirm() {
        guard canMove else { return }
        let destination = path
        dismiss()
        move(destination)
    }
}
