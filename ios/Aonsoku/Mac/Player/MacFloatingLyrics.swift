import AonsokuKit
import AppKit
import Perception

/// The floating lyrics window: a panel above every app and space, which
/// takes clicks without bringing the app forward. It opens as a strip with
/// the line being sung and grows into larger layouts as it is resized
/// (`MacFloatingLyricsLayout`). It keeps its frame between launches and
/// opens only when asked.
@MainActor
@Perceptible
final class MacFloatingLyrics {
    private(set) var isOpen = false

    @PerceptionIgnored private let context: AppContext
    @PerceptionIgnored private var panel: MacFloatingLyricsPanel?
    @PerceptionIgnored private var content: MacFloatingLyricsView?

    private static let defaultSize = NSSize(width: 460, height: 72)
    private static let frameName = "AonsokuFloatingLyrics"

    init(context: AppContext) {
        self.context = context
    }

    func toggle() {
        isOpen ? close() : open()
    }

    func open() {
        guard !isOpen else { return }
        let panel = panel ?? makePanel()
        self.panel = panel
        bringOnScreen(panel)
        isOpen = true
        content?.isActive = true
        panel.orderFrontRegardless()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        content?.isActive = false
        panel?.orderOut(nil)
    }

    private func makePanel() -> MacFloatingLyricsPanel {
        let panel = MacFloatingLyricsPanel(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.identifier = NSUserInterfaceItemIdentifier(MacWindowID.floatingLyrics)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isExcludedFromWindowsMenu = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        // The keyboard stays with the app in front.
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.minSize = MacFloatingLyricsLayout.minimumSize
        // The player's light controls, on the player's color.
        panel.appearance = NSAppearance(named: .darkAqua)

        let content = MacFloatingLyricsView(context: context)
        content.onClose = { [weak self] in self?.close() }
        panel.contentView = content
        self.content = content
        place(panel)
        // Brings back the frame saved last.
        panel.setFrameAutosaveName(Self.frameName)
        let t = context.t
        panel.observe { [weak panel] in
            panel?.title = t("native.floatingLyrics.title")
        }
        return panel
    }

    /// Near the bottom of the screen, in the middle.
    private func place(_ panel: NSPanel) {
        guard let area = NSScreen.main?.visibleFrame else { return }
        let size = Self.defaultSize
        panel.setFrame(
            NSRect(x: area.midX - size.width / 2, y: area.minY + 48, width: size.width, height: size.height),
            display: false
        )
    }

    /// The display it was last on may be gone.
    private func bringOnScreen(_ panel: NSPanel) {
        let center = NSPoint(x: panel.frame.midX, y: panel.frame.midY)
        guard !NSScreen.screens.contains(where: { $0.frame.contains(center) }) else { return }
        place(panel)
    }
}

/// A borderless panel that can still take the keyboard when a view in it
/// asks, as text selected in plain lyrics does.
final class MacFloatingLyricsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Layout

/// Where everything goes in the floating window of one size. The window's
/// shape picks one of four layouts:
/// - `strip`: low windows show one line of text, with the transport beside
///   it in wide ones and under the pointer in narrow ones;
/// - `card`: the cover beside the line, what follows it and the controls;
/// - `column`: tall windows scroll the full lyrics between the song and the
///   controls;
/// - `wide`: large landscape ones have them beside the cover and controls.
struct MacFloatingLyricsLayout: Equatable {
    enum Style: Equatable {
        case strip, card, column, wide

        /// Whether the full lyrics scroll in the window.
        var showsAllLyrics: Bool { self == .column || self == .wide }
    }

    static let minimumSize = NSSize(width: 260, height: 56)
    static let cornerRadius: CGFloat = 16
    static let transportHeight: CGFloat = 36
    static let largeTransportHeight: CGFloat = 44
    private static let windowButtonGap: CGFloat = 4

    let style: Style
    /// Sizes of the text on top and of the ones under it.
    private(set) var primarySize: CGFloat = 16
    private(set) var secondarySize: CGFloat = 12

    // Frames; nil hides the view.
    private(set) var cover: CGRect?
    /// The place of up to three lines of text, centered in it.
    private(set) var texts = CGRect.zero
    private(set) var textLines = 2
    private(set) var heart: CGRect?
    private(set) var lyrics: CGRect?
    private(set) var scrubber: CGRect?
    private(set) var transport: CGRect?
    private(set) var showsModeButtons = false
    private(set) var volume: CGRect?
    private(set) var closeButton = CGRect.zero
    private(set) var openButton = CGRect.zero

    static func style(for size: CGSize) -> Style {
        if size.height < 104 { return .strip }
        if size.height < 300 { return .card }
        return size.width >= 640 && size.width > size.height ? .wide : .column
    }

    init(size: CGSize, isHovered: Bool) {
        style = Self.style(for: size)
        switch style {
        case .strip: layoutStrip(size, isHovered: isHovered)
        case .card: layoutCard(size)
        case .column: layoutColumn(size)
        case .wide: layoutWide(size)
        }
        layoutWindowButtons()
    }

    private mutating func layoutStrip(_ size: CGSize, isHovered: Bool) {
        let padding: CGFloat = 8
        let side = size.height - padding * 2
        var leading = padding + 6
        if size.width >= 300 {
            cover = CGRect(x: padding, y: padding, width: side, height: side)
            leading = padding + side + 12
        } else if isHovered {
            // The window's buttons take the cover's place.
            leading = padding + 44 + 8
        }
        var trailing = size.width - padding - 8
        if isHovered || size.width >= 460 {
            let width = MacFloatingTransport.width(height: Self.transportHeight, showsModeButtons: false)
            transport = CGRect(
                x: size.width - padding - width, y: (size.height - Self.transportHeight) / 2,
                width: width, height: Self.transportHeight
            )
            trailing = size.width - padding - width - 8
        }
        primarySize = Self.clamp(size.height * 0.28, 14, 26)
        secondarySize = Self.clamp(primarySize * 0.62, 11, 14)
        texts = CGRect(x: leading, y: 0, width: max(trailing - leading, 0), height: size.height)
    }

    private mutating func layoutCard(_ size: CGSize) {
        let padding: CGFloat = 14
        var area = CGRect(origin: .zero, size: size).insetBy(dx: padding, dy: padding)
        if size.width >= 320 {
            let side = min(area.height, size.width * 0.36)
            cover = CGRect(x: area.minX, y: area.midY - side / 2, width: side, height: side)
            area.origin.x += side + 16
            area.size.width -= side + 16
        }
        placeControls(in: &area, height: Self.transportHeight, showsScrubber: size.height >= 176, showsVolume: false)
        // Favorite ends the transport's row where it does not touch it.
        if let row = transport {
            let width = MacFloatingTransport.width(height: row.height, showsModeButtons: showsModeButtons)
            if (row.width - width) / 2 >= 36 {
                heart = CGRect(x: row.maxX - 32, y: row.midY - 16, width: 32, height: 32)
            }
        }
        primarySize = Self.clamp(min(size.height * 0.16, size.width * 0.055), 16, 30)
        secondarySize = Self.clamp(primarySize * 0.6, 12, 16)
        texts = area
        textLines = area.height >= (primarySize + secondarySize * 2) * 1.25 + 8 ? 3 : 2
    }

    private mutating func layoutColumn(_ size: CGSize) {
        var area = CGRect(origin: .zero, size: size).insetBy(dx: 16, dy: 14)
        let header: CGFloat = 48
        let side = CGRect(x: area.minX, y: area.minY, width: header, height: header)
        cover = side
        heart = CGRect(x: area.maxX - 32, y: side.midY - 16, width: 32, height: 32)
        texts = CGRect(x: side.maxX + 12, y: area.minY, width: max(area.width - header - 12 - 40, 0), height: header)
        area.origin.y += header
        area.size.height -= header
        placeControls(in: &area, height: Self.largeTransportHeight, showsScrubber: true, showsVolume: size.height >= 460)
        // The lyrics keep their own insets and fade at the edges.
        lyrics = CGRect(x: 0, y: area.minY, width: size.width, height: max(area.height, 0))
    }

    private mutating func layoutWide(_ size: CGSize) {
        let padding: CGFloat = 20
        let width = min(size.width * 0.4, 340)
        var area = CGRect(x: padding, y: padding, width: width - padding, height: size.height - padding * 2)
        placeControls(in: &area, height: Self.largeTransportHeight, showsScrubber: true, showsVolume: size.height >= 460)
        let row: CGFloat = 44
        let side = max(min(area.width, area.height - row - 12), 0)
        let top = area.minY + max(area.height - side - 12 - row, 0) / 2
        cover = CGRect(x: area.midX - side / 2, y: top, width: side, height: side)
        texts = CGRect(x: area.minX, y: top + side + 12, width: max(area.width - 40, 0), height: row)
        heart = CGRect(x: area.maxX - 32, y: texts.midY - 16, width: 32, height: 32)
        lyrics = CGRect(x: width + 8, y: 0, width: max(size.width - width - 8, 0), height: size.height)
    }

    /// Takes the rows of controls off the bottom of `area`: the scrubber,
    /// the transport and the volume.
    private mutating func placeControls(
        in area: inout CGRect, height: CGFloat, showsScrubber: Bool, showsVolume: Bool
    ) {
        func row(_ height: CGFloat, gap: CGFloat) -> CGRect {
            let frame = CGRect(x: area.minX, y: area.maxY - height, width: area.width, height: height)
            area.size.height = max(area.height - height - gap, 0)
            return frame
        }
        if showsVolume { volume = row(MacCapsuleSlider.height, gap: 6) }
        transport = row(height, gap: 4)
        if showsScrubber { scrubber = row(MacScrubberView.height, gap: 6) }
        showsModeButtons = area.width >= MacFloatingTransport.width(height: height, showsModeButtons: true)
    }

    /// Close and Open Now Playing, over the cover's corner while the pointer
    /// is in the window, or over all of a small cover.
    private mutating func layoutWindowButtons() {
        var side: CGFloat = 22
        var origin = CGPoint(x: 8, y: 8)
        if let cover {
            side = min(side, (cover.width - Self.windowButtonGap) / 2)
            let width = side * 2 + Self.windowButtonGap
            origin = cover.width >= 88
                ? CGPoint(x: cover.minX + 6, y: cover.minY + 6)
                : CGPoint(x: cover.midX - width / 2, y: cover.midY - side / 2)
        } else if style == .strip {
            origin.y = texts.midY - side / 2
        }
        closeButton = CGRect(origin: origin, size: CGSize(width: side, height: side))
        openButton = closeButton.offsetBy(dx: side + Self.windowButtonGap, dy: 0)
    }

    /// Whole points, so that a resize does not set new fonts all the time.
    private static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(max(value, low), high).rounded()
    }
}
