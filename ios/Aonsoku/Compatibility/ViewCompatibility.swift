import AonsokuKit
import Perception
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// Keep availability decisions here so pages share one fallback on older systems.
extension View {
    @ViewBuilder
    func appGlass<S: Shape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
    }

    @ViewBuilder
    func appGlassButtonStyle(prominent: Bool = false) -> some View {
        if prominent {
            #if os(macOS)
            buttonStyle(AppProminentButtonStyle())
            #else
            if #available(iOS 26, *) { buttonStyle(.glassProminent) }
            else { buttonStyle(.borderedProminent) }
            #endif
        } else if #available(iOS 26, macOS 26, *) {
            buttonStyle(.glass)
        } else {
            buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    func appSymbolTransition() -> some View {
        if #available(iOS 17, *) { contentTransition(.symbolEffect(.replace)) }
        else { self }
    }

    @ViewBuilder
    func appNumericTransition() -> some View {
        if #available(iOS 17, *) { contentTransition(.numericText()) }
        else { self }
    }

    @ViewBuilder
    func appSymbolBounce<T: Equatable>(value: T) -> some View {
        if #available(iOS 17, *) { symbolEffect(.bounce, value: value) }
        else { self }
    }

    @ViewBuilder
    func appOnChange<T: Equatable>(
        of value: T, initial: Bool = false, _ action: @escaping (T, T) -> Void
    ) -> some View {
        if #available(iOS 17, *) { onChange(of: value, initial: initial, action) }
        else { modifier(AppChangeObserver(value: value, initial: initial, action: action)) }
    }

    func appOnChange<T: Equatable>(
        of value: T, initial: Bool = false, _ action: @escaping () -> Void
    ) -> some View {
        appOnChange(of: value, initial: initial) { _, _ in action() }
    }

    @ViewBuilder
    func appFeedback<T: Equatable>(
        trigger: T, _ feedback: @escaping (T, T) -> AppFeedback?
    ) -> some View {
        if #available(iOS 17, *) {
            sensoryFeedback(trigger: trigger) { old, new in feedback(old, new)?.sensory }
        } else {
            appOnChange(of: trigger) { old, new in feedback(old, new)?.play() }
        }
    }

    @ViewBuilder
    func appHideScrollEdgeEffects(for edges: Edge.Set = .all, isHidden: Bool = true) -> some View {
        if #available(iOS 26, macOS 26, *) { scrollEdgeEffectHidden(isHidden, for: edges) }
        else { self }
    }

    @ViewBuilder
    func appSoftScrollEdgeEffect(for edges: Edge.Set, isEnabled: Bool = true) -> some View {
        if #available(iOS 26, macOS 26, *) { scrollEdgeEffectStyle(isEnabled ? .soft : nil, for: edges) }
        else { self }
    }

    @ViewBuilder
    func appBackgroundExtensionEffect() -> some View {
        if #available(iOS 26, macOS 26, *) { backgroundExtensionEffect() }
        else { self }
    }

    @ViewBuilder
    func appAlwaysBounceVertically() -> some View {
        if #available(iOS 16.4, *) { scrollBounceBehavior(.always) }
        else { self } // QueueHeaderTrackingReader also sets UIKit's bounce flags.
    }

    @ViewBuilder
    func appListSectionSpacing(_ spacing: CGFloat) -> some View {
        #if os(macOS)
        self // Mac lists space their sections themselves.
        #else
        if #available(iOS 17, *) { listSectionSpacing(spacing) }
        else { environment(\.defaultMinListHeaderHeight, spacing) }
        #endif
    }

    @ViewBuilder
    func appScrollTargetLayout() -> some View {
        if #available(iOS 17, *) { scrollTargetLayout() }
        else { self }
    }

    @ViewBuilder
    func appViewAlignedScrolling() -> some View {
        if #available(iOS 17, *) { scrollTargetBehavior(.viewAligned) }
        else { self }
    }

    /// Snaps a shelf to its tiles. On a Mac shelves scroll freely: in macOS 27
    /// one that snaps and was scrolled by code crashes when the list it is in
    /// goes away.
    @ViewBuilder
    func appShelfSnapping() -> some View {
        #if os(macOS)
        self
        #else
        appViewAlignedScrolling()
        #endif
    }

    @ViewBuilder
    func appScrollClipDisabled() -> some View {
        #if canImport(UIKit)
        if #available(iOS 17, *) { scrollClipDisabled() }
        else { background(LegacyScrollObserver(configure: { $0.clipsToBounds = false })) }
        #else
        scrollClipDisabled()
        #endif
    }

    func appHorizontalScrollMargins(_ margin: CGFloat) -> some View {
        modifier(HorizontalScrollMargins(margin: margin))
    }

    func appContainerRelativeFrame(
        _ axes: Axis.Set, count: Int = 1, span: Int = 1, spacing: CGFloat = 0
    ) -> some View {
        modifier(HorizontalRelativeFrame(count: count, span: span, spacing: spacing))
    }
}

#if os(macOS)
/// The system's prominent button. That one loses its color in an inactive
/// window, which leaves a light label on a white capsule; this one keeps it.
private struct AppProminentButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.themeContext) private var theme

    func makeBody(configuration: Configuration) -> some View {
        let palette = theme.palette
        let label = configuration.label
            .padding(.horizontal, controlSize == .large ? 15 : 10)
            .padding(.vertical, controlSize == .large ? 7 : 3)
            .foregroundStyle(palette.primaryForeground)
        Group {
            if #available(macOS 26, *) {
                label
                    .background(appearsActive ? .clear : palette.primary, in: .capsule)
                    .glassEffect(.regular.tint(palette.primary).interactive(), in: .capsule)
            } else {
                label.background(palette.primary, in: .capsule)
            }
        }
        .contentShape(.capsule)
        .opacity(configuration.isPressed ? 0.75 : (isEnabled ? 1 : 0.45))
    }
}
#endif

private struct AppChangeObserver<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void
    @State private var previous: Value
    @State private var appeared = false

    init(value: Value, initial: Bool, action: @escaping (Value, Value) -> Void) {
        self.value = value
        self.initial = initial
        self.action = action
        _previous = State(initialValue: value)
    }

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !appeared else { return }
                appeared = true
                previous = value
                if initial { action(value, value) }
            }
            .onChange(of: value) { next in
                let old = previous
                previous = next
                action(old, next)
            }
    }
}

extension AppFeedback {
    @available(iOS 17, *)
    var sensory: SensoryFeedback {
        switch self {
        case .selection: .selection
        case .lightImpact: .impact(weight: .light)
        case .success: .success
        case .error: .error
        }
    }
}

extension ToolbarContent {
    @ToolbarContentBuilder
    func appHideSharedBackground() -> some ToolbarContent {
        if #available(iOS 26, macOS 26, *) { sharedBackgroundVisibility(.hidden) }
        else { self }
    }
}

struct AppUnavailableView<Label: View, Description: View, Actions: View>: View {
    @ViewBuilder var label: Label
    @ViewBuilder var description: Description
    @ViewBuilder var actions: Actions

    var body: some View {
        WithPerceptionTracking {
            if #available(iOS 17, *) {
                ContentUnavailableView { label } description: { description } actions: { actions }
                    // A Mac form proposes no more than the ideal width.
                    .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 16) {
                    label.labelStyle(UnavailableLabelStyle())
                    description
                        .font(.subheadline)
                        .themeForeground(.mutedForeground)
                    actions
                }
                .multilineTextAlignment(.center)
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

private struct UnavailableLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 16) {
            configuration.icon.font(.system(size: 44)).themeForeground(.mutedForeground)
            configuration.title.font(.headline)
        }
    }
}

private struct ScrollWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

private extension EnvironmentValues {
    var legacyScrollWidth: CGFloat? {
        get { self[ScrollWidthKey.self] }
        set { self[ScrollWidthKey.self] = newValue }
    }
}

private struct HorizontalScrollMargins: ViewModifier {
    let margin: CGFloat
    @State private var width: CGFloat = 0

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content.contentMargins(.horizontal, margin, for: .scrollContent)
        } else {
            content
                .environment(\.legacyScrollWidth, max(0, width - margin * 2))
                .padding(.horizontal, margin)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        }
    }
}

private struct HorizontalRelativeFrame: ViewModifier {
    let count: Int
    let span: Int
    let spacing: CGFloat
    @Environment(\.legacyScrollWidth) private var width

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content.containerRelativeFrame(.horizontal, count: count, span: span, spacing: spacing)
        } else {
            let available = width ?? 0
            let unit = max(0, (available - CGFloat(count - 1) * spacing) / CGFloat(count))
            content.frame(width: unit * CGFloat(span) + CGFloat(span - 1) * spacing)
        }
    }
}

extension View {
    func appInteractiveGlass<S: Shape>(in shape: S) -> some View {
        appGlass(in: shape, interactive: true)
    }

    @ViewBuilder
    func appZeroVerticalScrollMargins() -> some View {
        if #available(iOS 17, *) { contentMargins(.vertical, 0, for: .scrollContent) }
        else { self }
    }
}

struct AppCloseButton: View {
    let action: () -> Void
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            #if os(macOS)
            Button(t("fullscreen.close"), systemImage: "xmark", action: action)
                .help(t("fullscreen.close"))
            #else
            if #available(iOS 26, *) {
                Button(role: .close, action: action)
            } else {
                Button(action: action) { Image(systemName: "xmark") }
                    .accessibilityLabel(t("fullscreen.close"))
            }
            #endif
        }
    }
}

struct AppCancelButton: View {
    let action: () -> Void
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if #available(iOS 26, macOS 26, *) { Button(role: .cancel, action: action) }
            else { Button(t("generic.cancel"), role: .cancel, action: action) }
        }
    }
}

struct AppSaveButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        #if os(macOS)
        // The confirm role would title a Mac sheet's button "Done"; name it
        // after what it does, and let Return press it.
        Button(title, action: action).keyboardShortcut(.defaultAction)
        #else
        if #available(iOS 26, *) { Button(role: .confirm, action: action).accessibilityLabel(title) }
        else { Button(title, action: action).fontWeight(.semibold) }
        #endif
    }
}

extension View {
    @ViewBuilder
    func appCircularButtonBorder() -> some View {
        if #available(iOS 17, *) { buttonBorderShape(.circle) }
        else { buttonBorderShape(.capsule) }
    }
}

enum AppStyle {
    static var tertiaryFill: AnyShapeStyle {
        #if canImport(UIKit)
        if #available(iOS 17, *) { AnyShapeStyle(.fill.tertiary) }
        else { AnyShapeStyle(Color(uiColor: .tertiarySystemFill)) }
        #else
        AnyShapeStyle(.fill.tertiary)
        #endif
    }
}

extension View {
    @ViewBuilder
    func appHideNavigationBarBackground(_ isHidden: Bool = true) -> some View {
        #if os(macOS)
        self
        #else
        if #available(iOS 18, *) { toolbarBackgroundVisibility(isHidden ? .hidden : .automatic, for: .navigationBar) }
        else { toolbarBackground(isHidden ? .hidden : .automatic, for: .navigationBar) }
        #endif
    }

    @ViewBuilder
    func appHideNavigationTitle(_ isHidden: Bool = true) -> some View {
        if #available(iOS 18, *) { toolbar(removing: isHidden ? .title : nil) }
        else if isHidden { navigationTitle("") }
        else { self }
    }
}

extension Color {
    func appMix(with other: Color, by fraction: Double) -> Color {
        #if canImport(UIKit)
        if #available(iOS 18, *) { return mix(with: other, by: fraction, in: .device) }
        let base = UIColor(self)
        let cover = UIColor(other)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        var coverRed: CGFloat = 0, coverGreen: CGFloat = 0, coverBlue: CGFloat = 0, coverAlpha: CGFloat = 0
        guard base.getRed(&red, green: &green, blue: &blue, alpha: &alpha),
              cover.getRed(&coverRed, green: &coverGreen, blue: &coverBlue, alpha: &coverAlpha) else { return self }
        let amount = CGFloat(min(max(fraction, 0), 1))
        return Color(.sRGB,
            red: Double(red + (coverRed - red) * amount),
            green: Double(green + (coverGreen - green) * amount),
            blue: Double(blue + (coverBlue - blue) * amount),
            opacity: Double(alpha + (coverAlpha - alpha) * amount)
        )
        #else
        return mix(with: other, by: fraction, in: .device)
        #endif
    }
}

extension View {
    func appNavigationSubtitle(_ subtitle: String) -> some View {
        modifier(AppNavigationSubtitle(subtitle: subtitle))
    }
}

private struct AppNavigationSubtitle: ViewModifier {
    let subtitle: String
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?
    @Environment(\.padPageDestination) private var destination

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let visibleSubtitle = chrome?.hidesPageTitleBar == true || destination != nil ? "" : subtitle
            if #available(iOS 26, *) {
                content.navigationSubtitle(visibleSubtitle)
            } else {
                content.safeAreaInset(edge: .top, spacing: 0) {
                    if !visibleSubtitle.isEmpty {
                        Text(visibleSubtitle)
                            .font(.caption)
                            .themeForeground(.mutedForeground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.bottom, 4)
                            .themeBackground(.page, in: Rectangle())
                    }
                }
            }
        }
    }
}

extension View {
    @ViewBuilder
    func appSafeAreaBar<Bar: View>(
        edge: VerticalEdge, @ViewBuilder content: @escaping () -> Bar
    ) -> some View {
        if #available(iOS 26, macOS 26, *) {
            #if os(iOS)
            if edge == .top {
                modifier(TopSafeAreaBar(bar: content))
            } else {
                safeAreaBar(edge: edge) { WithPerceptionTracking { content() } }
            }
            #else
            safeAreaBar(edge: edge) { WithPerceptionTracking { content() } }
            #endif
        } else {
            safeAreaInset(edge: edge, spacing: 0) {
                WithPerceptionTracking { content().background { LegacySafeAreaBarBackground(edge: edge) } }
            }
        }
    }
}

extension View {
    /// Content beside Back, at the leading end of the navigation bar. A Mac
    /// top bar holds only Back, the title and the page's actions, so there
    /// it is a bar pinned under it, at the page's margins.
    @ViewBuilder
    func appLeadingBarItem<Item: View>(
        _ isEnabled: Bool = true, @ViewBuilder item: @escaping () -> Item
    ) -> some View {
        if isEnabled {
            #if os(macOS)
            appPinnedTopBar {
                item()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .pageMargins()
                    .padding(.bottom, 4)
            }
            #else
            toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    WithPerceptionTracking { item() }
                }
                .appHideSharedBackground()
            }
            #endif
        } else {
            self
        }
    }
}

extension View {
    /// A soft blur from the window's top down past the page's top bars,
    /// fading out below them, so rows that scroll under the navigation bar
    /// and the bars pinned under it blur away. Apply it inside those bars.
    /// Where the system's scroll edge already blurs them (an iPad's top bar
    /// on iOS 26) and on a Mac, whose top bar has its own, it adds nothing.
    func appTopBarsBlur() -> some View {
        #if os(iOS)
        modifier(TopBarsBlurModifier())
        #else
        self
        #endif
    }
}

#if os(iOS)
@available(iOS 26, *)
private struct TopSafeAreaBar<Bar: View>: ViewModifier {
    @ViewBuilder let bar: () -> Bar
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if chrome?.isTopBarMode == true {
                content.safeAreaBar(edge: .top) {
                    WithPerceptionTracking { bar() }
                }
            } else {
                content.safeAreaInset(edge: .top, spacing: 0) {
                    WithPerceptionTracking { bar() }
                }
            }
        }
    }
}
#endif

private struct LegacySafeAreaBarBackground: View {
    let edge: VerticalEdge
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    var body: some View {
        WithPerceptionTracking {
            if edge != .top || chrome?.isPadRegular != true {
                Rectangle().fill(.regularMaterial)
            }
        }
    }
}
