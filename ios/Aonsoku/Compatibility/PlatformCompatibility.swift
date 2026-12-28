import AonsokuKit
import Perception
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// Where iOS and macOS disagree on a SwiftUI API, the screens call the
// `app`-prefixed spelling here, so no screen branches on the platform itself.
// `ViewCompatibility` does the same for older systems.

// MARK: - Observation

#if os(macOS)
/// SwiftUI's `Bindable`. `Perception.Bindable` is obsolete from macOS 14, and
/// `@Perceptible` types are `Observable` there.
typealias AppBindable = SwiftUI.Bindable
#else
typealias AppBindable = Perception.Bindable
#endif

// MARK: - Names

#if os(macOS)
/// ApplicationServices ships QuickDraw's `RGBColor`, which AppKit and SwiftUI
/// bring into scope on macOS next to `AonsokuKit.RGBColor`. A declaration in
/// this module wins over both, so the app's bare `RGBColor` keeps meaning the
/// cover color.
typealias RGBColor = AonsokuKit.RGBColor
#endif

// MARK: - Images

extension Image {
    /// A bitmap from the image cache, whichever toolkit made it.
    init(platformImage image: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: image)
        #else
        self.init(nsImage: image)
        #endif
    }
}

// MARK: - Device

enum AppDevice {
    /// Whether this is an iPad, whatever size its window has.
    @MainActor static var isPad: Bool {
        #if canImport(UIKit)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    /// The name the user gave this device, such as "Ada's iPhone".
    @MainActor static var name: String {
        #if canImport(UIKit)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        #endif
    }

    /// The SF Symbol family `DeviceSymbol` knows this platform by.
    static var platform: String {
        #if canImport(UIKit)
        "ios"
        #else
        "macos"
        #endif
    }

    /// Whether shaking the device can open the native debug panel (iOS/iPadOS).
    static var supportsShakeToDebug: Bool {
        #if canImport(UIKit)
        true
        #else
        false
        #endif
    }

    /// Opens the native player debug panel on iOS/iPadOS.
    @MainActor static func openDebugPanel() {
        #if canImport(UIKit)
        NotificationCenter.default.post(name: .openDebugPanel, object: nil)
        #endif
    }
}

// MARK: - Navigation and toolbars

enum AppTitleDisplayMode {
    case inline
    case large
}

extension ToolbarItemPlacement {
    /// The trailing end of the navigation bar, or a Mac toolbar's actions.
    static var appTrailing: ToolbarItemPlacement {
        #if os(macOS)
        .primaryAction
        #else
        .navigationBarTrailing
        #endif
    }
}

extension View {
    /// Inline or large navigation title. A Mac window has one title style.
    func appTitleDisplayMode(_ mode: AppTitleDisplayMode) -> some View {
        #if os(macOS)
        toolbarTitleDisplayMode(mode == .inline ? .inline : .automatic)
        #else
        navigationBarTitleDisplayMode(mode == .inline ? .inline : .large)
        #endif
    }

    /// Shows the navigation bar, which an iPad page may hide. A Mac window
    /// keeps its toolbar.
    func appShowNavigationBar() -> some View {
        #if os(macOS)
        self
        #else
        toolbar(.visible, for: .navigationBar)
        #endif
    }

    /// The color scheme of the navigation bar. A Mac window's toolbar with one
    /// of its own paints its background over the page.
    func appToolbarColorScheme(_ scheme: ColorScheme?) -> some View {
        #if os(macOS)
        self
        #else
        toolbarColorScheme(scheme, for: .navigationBar)
        #endif
    }
}

// MARK: - Sheets

/// A sheet's page, in a navigation stack for its bar. A Mac sheet shows no
/// buttons in the bar of a stack, so the page has one of its own there.
struct AppSheetStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        content()
        #else
        NavigationStack(root: content)
        #endif
    }
}

/// An editor's form, with its title above it and Cancel and Save below it.
struct AppEditorStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        MacEditorStack(content: content)
        #else
        NavigationStack(root: content)
        #endif
    }
}

/// Where the bar of a sheet has its close button. A Mac sheet always has it at
/// the trailing end of its bar, as the web app does.
enum AppSheetClosePlacement {
    case cancellation
    case leading
    case trailing

    #if !os(macOS)
    var toolbar: ToolbarItemPlacement {
        switch self {
        case .cancellation: .cancellationAction
        case .leading: .navigationBarLeading
        case .trailing: .navigationBarTrailing
        }
    }
    #endif
}

extension View {
    /// A sheet that opens half high and can be pulled up. On a Mac, where
    /// sheets have no detents, it has the size of an iPad's.
    @ViewBuilder
    func appResizableSheet() -> some View {
        #if os(macOS)
        modifier(MacListSheet())
        #else
        presentationDetents([.medium, .large])
        #endif
    }

    /// The bar of a sheet's page: its title and its close button.
    func appSheetBar(
        _ title: String, close placement: AppSheetClosePlacement, action: @escaping () -> Void
    ) -> some View {
        #if os(macOS)
        modifier(MacSheetBar(title: title, action: action) { EmptyView() })
        #else
        navigationTitle(title)
            .appTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: placement.toolbar) {
                    WithPerceptionTracking { AppCloseButton(action: action) }
                }
            }
        #endif
    }

    /// The bar of a sheet's page, with buttons at its trailing end.
    func appSheetBar<Actions: View>(
        _ title: String, close placement: AppSheetClosePlacement, action: @escaping () -> Void,
        @ViewBuilder actions: @escaping () -> Actions
    ) -> some View {
        #if os(macOS)
        modifier(MacSheetBar(title: title, action: action, actions: actions))
        #else
        navigationTitle(title)
            .appTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: placement.toolbar) {
                    WithPerceptionTracking { AppCloseButton(action: action) }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    WithPerceptionTracking { actions() }
                }
            }
        #endif
    }

    /// A search field below a sheet's title that is always shown. Call it
    /// before `appSheetBar`.
    func appSearchableDrawer(text: Binding<String>, prompt: String) -> some View {
        #if os(macOS)
        modifier(MacSheetSearchField(text: text, prompt: prompt))
        #else
        searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
        #endif
    }
}

// MARK: - Text input

enum AppAutocapitalization {
    case never
    case words
}

extension View {
    /// Capitalization of typed text. Macs do not capitalize while typing.
    func appAutocapitalization(_ mode: AppAutocapitalization) -> some View {
        #if os(macOS)
        self
        #else
        textInputAutocapitalization(mode == .never ? .never : .words)
        #endif
    }

    /// A web address: the URL keyboard and content type, and no capitalization.
    func appURLField() -> some View {
        #if os(macOS)
        self
        #else
        keyboardType(.URL)
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
        #endif
    }

    /// A whole number: the number pad where there is no keyboard.
    func appNumberField() -> some View {
        #if os(macOS)
        self
        #else
        keyboardType(.numberPad)
        #endif
    }

    /// The URL keyboard alone, for fields that set the rest themselves.
    func appURLKeyboard() -> some View {
        #if os(macOS)
        self
        #else
        keyboardType(.URL)
        #endif
    }
}

// MARK: - Lists and paging

extension View {
    /// Pages the content horizontally without an index. Only iOS 16 uses it;
    /// a Mac has the aligned-scrolling carousel.
    func appPageTabViewStyle() -> some View {
        #if os(macOS)
        self
        #else
        tabViewStyle(.page(indexDisplayMode: .never))
        #endif
    }

    /// Shows a list's reordering handles at all times, when `isActive`. A Mac
    /// list reorders by dragging its rows.
    func appAlwaysEditing(_ isActive: Bool = true) -> some View {
        #if os(macOS)
        self
        #else
        transformEnvironment(\.editMode) { editMode in
            if isActive {
                editMode = .constant(.active)
            }
        }
        #endif
    }
}

/// Cards as wide as the page between its margins, one at a time: a scroll view
/// that snaps to them and is bound to the one it shows, on iOS with
/// `CarouselSnapper`'s spring. iOS 16 pages a `TabView` instead.
@available(iOS 17, *)
struct AppCarousel<Card: View>: View {
    let pageCount: Int
    @Binding var selection: Int?
    let margin: CGFloat
    /// True while a drag or an animation moves it.
    let onScrollingChange: (Bool) -> Void
    @ViewBuilder let card: (Int) -> Card

    var body: some View {
        #if os(macOS)
        // After a resize macOS 27 counts the leading inset of a snapping scroll
        // view twice, and content margins and the sidebar's safe area both are
        // one. So half of the margin goes around the scroll view, which keeps it
        // out of the safe area, and half around each card. The hairline that is
        // left rounds to no inset, but keeps the card before the shown one in the
        // lazy stack: it shows through the sidebar.
        let hairline: CGFloat = 0.1
        pages(spacing: 0, cardPadding: margin / 2)
            .appHorizontalScrollMargins(hairline)
            .padding(.horizontal, margin / 2 - hairline)
            .modifier(CarouselPaging(pageCount: pageCount, selection: $selection))
            .appOnScrollPhaseChange { _, phase in onScrollingChange(phase != .idle) }
        #else
        pages(spacing: margin, cardPadding: 0)
            .appHorizontalScrollMargins(margin)
        #endif
    }

    private func pages(spacing: CGFloat, cardPadding: CGFloat) -> some View {
        ScrollView(.horizontal) {
            #if os(macOS)
            LazyHStack(spacing: spacing) { cards(padding: cardPadding) }
                .appScrollTargetLayout()
            #else
            // Not lazy: `CarouselSnapper` measures the pages by its width.
            HStack(spacing: spacing) { cards(padding: cardPadding) }
                .background {
                    CarouselSnapper(
                        pageCount: pageCount, selection: $selection, spacing: spacing,
                        onScrollingChange: onScrollingChange
                    )
                }
            #endif
        }
        #if os(macOS)
        .appViewAlignedScrolling()
        .scrollPosition(id: $selection)
        #endif
        .scrollIndicators(.never)
        .appScrollClipDisabled()
    }

    private func cards(padding: CGFloat) -> some View {
        ForEach(0..<pageCount, id: \.self) { page in
            WithPerceptionTracking {
                card(page)
                    .padding(.horizontal, padding)
                    .appContainerRelativeFrame(.horizontal)
            }
        }
    }
}

// MARK: - Search and filter fields

extension View {
    /// The Search page's field in the navigation bar. A Mac's Search page has
    /// the regular-width iPad's field over its top instead.
    @ViewBuilder
    func appSearchField(
        _ isEnabled: Bool = true, text: Binding<String>, prompt: Text, onSubmit: @escaping () -> Void
    ) -> some View {
        #if os(macOS)
        self
        #else
        if isEnabled {
            searchable(text: text, prompt: prompt)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(of: .search, onSubmit)
        } else {
            self
        }
        #endif
    }

    /// A field that narrows what the page lists: a navigation drawer that
    /// collapses on scroll, a full-width field pinned in a regular-width iPad
    /// window, or the search field of the Mac window's toolbar. `onSubmit`
    /// runs on Return, for a field that searches rather than filters as it is
    /// typed in.
    @ViewBuilder
    func appFilterField(
        _ isEnabled: Bool = true, text: Binding<String>, prompt: String, onSubmit: (() -> Void)? = nil
    ) -> some View {
        if isEnabled {
            #if os(macOS)
            modifier(MacFilterField(text: text, prompt: prompt, onSubmit: onSubmit))
            #else
            modifier(FilterField(text: text, prompt: prompt, onSubmit: onSubmit))
            #endif
        } else {
            self
        }
    }
}

#if !os(macOS)
private struct FilterField: ViewModifier {
    @Binding var text: String
    let prompt: String
    let onSubmit: (() -> Void)?

    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if chrome?.isPadRegular == true {
                content
                    .scrollDismissesKeyboard(.immediately)
                    .appPinnedTopBar {
                        FullWidthSearchBar(text: $text, prompt: prompt, onSubmit: onSubmit ?? {})
                    }
            } else {
                content
                    .searchable(
                        text: $text,
                        placement: .navigationBarDrawer(displayMode: .automatic),
                        prompt: Text(prompt)
                    )
                    .onSubmit(of: .search) { onSubmit?() }
            }
        }
    }
}
#endif

extension View {
    /// A bar that stays below the navigation bar while the page scrolls. The
    /// page's heading, which is above it, knows its height.
    func appPinnedTopBar<Bar: View>(@ViewBuilder content: @escaping () -> Bar) -> some View {
        modifier(PinnedTopBar(bar: content))
    }
}

private struct PinnedTopBar<Bar: View>: ViewModifier {
    @ViewBuilder let bar: () -> Bar

    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .environment(\.pinnedTopBarHeight, height)
            .appSafeAreaBar(edge: .top) {
                bar().onGeometryChange(for: CGFloat.self, of: \.size.height) { height = $0 }
            }
    }
}

extension EnvironmentValues {
    @Entry var pinnedTopBarHeight: CGFloat = 0
}

// MARK: - Navigation chrome

extension View {
    /// A page of the main window's stacks. On a Mac its title and the
    /// stack's Back show in the window toolbar.
    func appStackPage() -> some View {
        #if os(macOS)
        modifier(MacStackPage())
        #else
        self
        #endif
    }

    /// A page's actions, in the navigation bar or a Mac window's toolbar.
    func appPageToolbar<Items: ToolbarContent>(
        @ToolbarContentBuilder _ items: @escaping () -> Items
    ) -> some View {
        toolbar(content: items)
    }

    func appPageAction<Item: View>(@ViewBuilder _ item: @escaping () -> Item) -> some View {
        appPageToolbar {
            ToolbarItem(placement: .appTrailing) {
                item()
                    .tint(nil)
            }
        }
    }
}

extension View {
    /// Grouped rows like the iOS default, which a Mac form draws as System
    /// Settings does. A Mac text field shows its own title beside it, so a
    /// field inside a labeled row hides it there, and its text ends at the
    /// row's trailing edge like every other value.
    func appGroupedFormStyle() -> some View {
        #if os(macOS)
        formStyle(.grouped)
            .labeledContentStyle(AppFormRowStyle())
        #else
        self
        #endif
    }

    /// A form field whose section header already names it. A Mac form would
    /// repeat that title beside the field; iOS shows only the prompt.
    func appFormFieldLabelHidden() -> some View {
        #if os(macOS)
        labelsHidden()
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct AppFormRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline) {
            configuration.label
            Spacer(minLength: 12)
            configuration.content
                .labelsHidden()
                .multilineTextAlignment(.trailing)
        }
    }
}
#endif

extension View {
    /// A menu drawn with its label alone and the surrounding button style,
    /// which a Mac menu otherwise replaces with a pop-up button.
    func appButtonMenu() -> some View {
        #if os(macOS)
        menuStyle(.button)
            .menuIndicator(.hidden)
        #else
        self
        #endif
    }
}

// MARK: - Page content

/// The `ScrollView` of a page in the main window. On a Mac its content ends with
/// the room for the player bar that `padPlayerBarInset` keeps on an iPad: AppKit
/// takes a bottom inset for a bar and passes no clicks on to the content there.
struct AppPageScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        ScrollView {
            content
                .padding(.bottom, MacPlayerBarPlacement.pageRoom)
        }
        .ignoresSafeArea(.container, edges: .bottom)
        #else
        ScrollView {
            content
        }
        #endif
    }
}

extension EnvironmentValues {
    /// True inside a list whose rows a Mac user selects. Its rows then leave
    /// clicks, menus and the primary action to the list.
    @Entry var appRowsSelectable = false
    @Entry var appListHorizontalInset: CGFloat = 0
}

/// The `List` of a page in the main window, with the player bar's room at its
/// end as in `AppPageScroll`. With a selection, a Mac user selects rows with
/// clicks, Shift and Command, and the arrow keys. iOS selects only while
/// editing, so there the rows act on a tap.
struct AppList<Selection: Hashable, Content: View>: View {
    private let selection: Binding<Set<Selection>>?
    private let content: Content

    init(selection: Binding<Set<Selection>>, @ViewBuilder content: () -> Content) {
        self.selection = selection
        self.content = content()
    }

    var body: some View {
        #if os(macOS)
        List(selection: selection) {
            content
            Color.clear
                .frame(height: MacPlayerBarPlacement.pageRoom)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .selectionDisabled()
                .accessibilityHidden(true)
        }
        .alternatingRowBackgrounds(.disabled)
        .scrollContentBackground(.hidden)
        .ignoresSafeArea(.container, edges: .bottom)
        .environment(\.appRowsSelectable, selection != nil)
        #else
        let list = List { content }
        if #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .pad {
            GeometryReader { proxy in
                // SwiftUI extends the backing collection view into a safe area
                // its edge touches. Leave one point of clearance so a docked
                // sidebar's inset can't shift the swiped row a second time.
                list
                    .padding(.leading, proxy.safeAreaInsets.leading > 0 ? 1 : 0)
                    .padding(.trailing, proxy.safeAreaInsets.trailing > 0 ? 1 : 0)
            }
        } else {
            list
        }
        #endif
    }
}

extension AppList where Selection == Never {
    init(@ViewBuilder content: () -> Content) {
        selection = nil
        self.content = content()
    }
}

extension View {
    /// Adds native row swipe menus on iOS and iPadOS.
    func appSwipeActions<Actions: View>(
        edge: HorizontalEdge,
        allowsFullSwipe: Bool,
        @ViewBuilder content: () -> Actions
    ) -> some View {
        #if os(iOS)
        swipeActions(edge: edge, allowsFullSwipe: allowsFullSwipe, content: content)
        #else
        self
        #endif
    }

    /// A plain list whose rows start at the page's margins: on a Mac they
    /// leave out the side margin AppKit's plain list adds.
    func appPlainListStyle() -> some View {
        #if os(macOS)
        listStyle(.plain)
            .environment(\.appListHorizontalInset, AppMetrics.macPlainListSideMargin)
        #else
        listStyle(.plain)
        #endif
    }

    /// Brings the Mac's rounded selection in to the page's row margins.
    func appSelectableListStyle() -> some View {
        #if os(macOS)
        // The inset style adds its own margin, so the rows start
        // `macSongListInset` in from the page. A content margin, not
        // padding: the list still spans the page, so the toolbar's blur
        // (its scroll edge) does too.
        listStyle(.inset)
            .environment(\.appListHorizontalInset, AppMetrics.macSongListInset)
            .contentMargins(
                .horizontal,
                AppMetrics.macSongListInset - AppMetrics.macInsetListSideMargin,
                for: .scrollContent
            )
        #else
        listStyle(.plain)
        #endif
    }

    /// The menu for the selected rows, or the right-clicked one, and what a
    /// double-click or Return does with them (macOS).
    func appSelectionMenu<Selection: Hashable, Menu: View>(
        forSelectionType type: Selection.Type,
        @ViewBuilder menu: @escaping (Set<Selection>) -> Menu,
        primaryAction: @escaping (Set<Selection>) -> Void
    ) -> some View {
        #if os(macOS)
        contextMenu(forSelectionType: type, menu: menu, primaryAction: primaryAction)
        #else
        self
        #endif
    }

    /// What Delete does with a Mac list's selection; nil when it does nothing.
    func appDeleteCommand(perform action: (() -> Void)?) -> some View {
        #if os(macOS)
        onDeleteCommand(perform: action)
        #else
        self
        #endif
    }

    /// A row of a Mac list that selects its rows that is not one to select,
    /// such as a header or a footer. iOS lists select no rows of their own.
    func appSelectionDisabled() -> some View {
        #if os(macOS)
        selectionDisabled()
        #else
        self
        #endif
    }

    /// The "…" menu at the end of a row: its symbol alone, answering taps and
    /// clicks on itself only, beside the row's own button.
    func appRowMenuStyle() -> some View {
        #if os(macOS)
        // A borderless button draws the symbol in the accent color, which a
        // selected row's highlight hides.
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        #else
        buttonStyle(.borderless)
            .menuIndicator(.hidden)
        #endif
    }

    /// Lets a row be dragged onto a playlist or the queue (macOS). A row that
    /// also moves within its list (`onMove`) hands the songs to the list's own
    /// drag instead, since a `draggable` row would no longer move.
    @ViewBuilder
    func appDraggableSongs(movesInList: Bool = false, _ songs: @escaping () -> [Song]) -> some View {
        #if os(macOS)
        if movesInList {
            itemProvider {
                let transfer = MacSongTransfer(songs: songs())
                let provider = NSItemProvider()
                provider.register(transfer)
                return provider
            }
        } else {
            draggable(MacSongTransfer(songs: songs()))
        }
        #else
        self
        #endif
    }
}

// MARK: - Metrics

/// Sizes that follow the pointing device: touch targets on iOS, the denser
/// rows and buttons of a Mac list.
enum AppMetrics {
    static let touchRowHeight: CGFloat = 44
    #if os(macOS)
    static let macSongListInset: CGFloat = 24
    /// Where AppKit's inset table style puts the rows of an `.inset` list:
    /// this far in from its sides, and the first one 10 points below its top.
    static let macInsetListSideMargin: CGFloat = 16
    static let macInsetListTopMargin: CGFloat = 10
    /// What AppKit's plain list style adds on each side of its rows.
    static let macPlainListSideMargin: CGFloat = 8
    static let macSongRowContentInset: CGFloat = 6
    static var macSongRowInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: macSongRowContentInset, bottom: 0, trailing: macSongRowContentInset)
    }
    #endif

    static var selectableSongArtwork: CGFloat {
        #if os(macOS)
        40
        #else
        touchRowHeight
        #endif
    }

    static var rowHeight: CGFloat {
        #if os(macOS)
        32
        #else
        touchRowHeight
        #endif
    }

    static func rowArtwork(mobileSize: CGFloat = touchRowHeight) -> CGFloat {
        #if os(macOS)
        34
        #else
        mobileSize
        #endif
    }

    static var rowVerticalInset: CGFloat {
        #if os(macOS)
        4
        #else
        6
        #endif
    }

    static var iconButton: CGFloat {
        #if os(macOS)
        26
        #else
        44
        #endif
    }

    /// Whether lists by name are grouped by letter, with an index at their
    /// edge. A Mac window shows enough of a list without.
    static var groupsByLetter: Bool {
        #if os(macOS)
        false
        #else
        true
        #endif
    }

    /// Whether a list's rows are selected with clicks, Shift and Command, as
    /// on a Mac (`AppList(selection:)`). iOS selects them in a page's own
    /// Select mode instead.
    static var selectsListRows: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    /// Whether the library's songs are a table with sortable columns (macOS).
    static var tabulatesSongs: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }
}

// MARK: - Pointer

extension View {
    /// A play button over a cover while the pointer rests on it (macOS),
    /// unless there is nothing to play.
    func appHoverPlayButton(
        label: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        #if os(macOS)
        modifier(HoverPlayButton(label: label, isEnabled: isEnabled, action: action))
        #else
        self
        #endif
    }

    /// Pull to refresh on iOS. A Mac page has none: the refresh action
    /// reaches every scroll view under the page, so a horizontal shelf
    /// would take vertical scrolling and pull to refresh of its own.
    func appRefreshable(
        action: @escaping @Sendable () async -> Void
    ) -> some View {
        #if os(macOS)
        self
        #else
        refreshable(action: action)
        #endif
    }

    /// Buttons at the ends of a horizontal shelf that scroll it by a page
    /// while the pointer is over it: a mouse wheel scrolls only vertically
    /// (macOS).
    func appShelfPaging() -> some View {
        #if os(macOS)
        modifier(ShelfPaging())
        #else
        self
        #endif
    }

    /// A tile of a shelf that begins with a square cover as wide as itself:
    /// `appShelfPaging` centers its buttons on the covers, not on the tiles
    /// with their captions (macOS).
    func appShelfCoverTile() -> some View {
        #if os(macOS)
        background {
            GeometryReader { geometry in
                Color.clear.preference(key: ShelfCoverHeight.self, value: geometry.size.width)
            }
        }
        #else
        self
        #endif
    }

    /// The pointing hand over a link in text, such as a See All title
    /// (macOS). An iPad pointer takes the link's hover effect instead.
    func appLinkPointer() -> some View {
        #if os(macOS)
        pointerStyle(.link)
        #else
        self
        #endif
    }
}

#if os(macOS)
private struct HoverPlayButton: ViewModifier {
    let label: String
    let isEnabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottomLeading) {
                if isHovered && isEnabled {
                    Button(action: action) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(.tint, in: .circle)
                            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                    .help(label)
                    .accessibilityLabel(label)
                    .transition(.opacity)
                }
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.15)) { isHovered = hovering }
            }
    }
}

/// The height of a shelf's covers; nil where its tiles have none.
private struct ShelfCoverHeight: PreferenceKey {
    static var defaultValue: CGFloat? { nil }

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = value ?? nextValue()
    }
}

private struct ShelfPaging: ViewModifier {
    @State private var position = ScrollPosition(edge: .leading)
    @State private var metrics = Metrics()
    @State private var isHovered = false

    private struct Metrics: Equatable {
        var offset: CGFloat = 0
        var content: CGFloat = 0
        var viewport: CGFloat = 0
    }

    @Environment(Localizer.self) private var t

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Metrics.self) { geometry in
                Metrics(
                    offset: geometry.contentOffset.x + geometry.contentInsets.leading,
                    content: geometry.contentSize.width + geometry.contentInsets.leading + geometry.contentInsets.trailing,
                    viewport: geometry.containerSize.width
                )
            } action: { _, new in
                metrics = new
            }
            .overlayPreferenceValue(ShelfCoverHeight.self, alignment: .leading) { coverHeight in
                if isHovered, metrics.offset > 1 {
                    pageButton(-1, systemImage: "chevron.backward", label: t("navigation.back"))
                        .modifier(CoverCentered(coverHeight: coverHeight))
                }
            }
            .overlayPreferenceValue(ShelfCoverHeight.self, alignment: .trailing) { coverHeight in
                if isHovered, metrics.offset < metrics.content - metrics.viewport - 1 {
                    pageButton(1, systemImage: "chevron.forward", label: t("native.mac.navigation.forward"))
                        .modifier(CoverCentered(coverHeight: coverHeight))
                }
            }
            .onHover { isHovered = $0 }
    }

    private func pageButton(_ direction: CGFloat, systemImage: String, label: String) -> some View {
        PageButton(systemImage: systemImage, label: label) {
            let maximum = max(metrics.content - metrics.viewport, 0)
            let target = min(max(metrics.offset + direction * metrics.viewport * 0.85, 0), maximum)
            withAnimation(.smooth(duration: 0.4)) {
                position.scrollTo(x: target)
            }
        }
        .padding(.horizontal, 6)
    }
}

/// Centers a paging button on the covers at the top of a shelf, or on the
/// whole shelf without them.
private struct CoverCentered: ViewModifier {
    let coverHeight: CGFloat?

    func body(content: Content) -> some View {
        content
            .frame(height: coverHeight)
            .frame(maxHeight: .infinity, alignment: coverHeight == nil ? .center : .top)
    }
}

/// The shelves' paging buttons, where theirs are, for a carousel: they step
/// it a card at a time.
private struct CarouselPaging: ViewModifier {
    let pageCount: Int
    @Binding var selection: Int?

    @State private var isHovered = false

    @Environment(Localizer.self) private var t

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .leading) {
                if isHovered, let selection, selection > 0 {
                    PageButton(systemImage: "chevron.backward", label: t("navigation.back")) { step(-1) }
                        .padding(.horizontal, 6)
                }
            }
            .overlay(alignment: .trailing) {
                if isHovered, let selection, selection < pageCount - 1 {
                    PageButton(systemImage: "chevron.forward", label: t("native.mac.navigation.forward")) { step(1) }
                        .padding(.horizontal, 6)
                }
            }
            .onHover { isHovered = $0 }
    }

    private func step(_ direction: Int) {
        withAnimation(.smooth(duration: 0.6)) {
            selection = min(max((selection ?? 0) + direction, 0), pageCount - 1)
        }
    }
}

private struct PageButton: View {
    let systemImage: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 30, height: 30)
                .background(.regularMaterial, in: .circle)
                .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
#endif
