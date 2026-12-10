#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// The system text styles the screens use, named as in SwiftUI.
enum AppTextStyle: Hashable {
    case largeTitle
    case title
    case title2
    case title3
    case headline
    case subheadline
    case body
    case callout
    case footnote
    case caption
    case caption2

    #if canImport(UIKit)
    var platformStyle: UIFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        }
    }
    #else
    var platformStyle: NSFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        }
    }
    #endif
}

extension PlatformFont {
    #if canImport(UIKit)
    /// The system font of `style`, as SwiftUI's `.font(.style)` or, with a
    /// weight, `.font(.style.weight(weight))`. Scaled for the current text
    /// size; labels that adjust for the content size category rescale it.
    static func text(_ style: AppTextStyle, weight: Weight? = nil) -> UIFont {
        let textStyle = style.platformStyle
        guard let weight else { return .preferredFont(forTextStyle: textStyle) }
        let standard = UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: standardTextSize)
        return UIFontMetrics(forTextStyle: textStyle)
            .scaledFont(for: .systemFont(ofSize: standard.pointSize, weight: weight))
    }

    /// A Poppins heading, as SwiftUI's `displayFont(_:)`: scaled for the
    /// text size of `traits` (the app's when nil) like the style's system
    /// text style; labels that adjust for the content size category
    /// rescale it.
    static func display(_ style: DisplayStyle, compatibleWith traits: UITraitCollection? = nil) -> UIFont {
        let category = traits?.preferredContentSizeCategory
            ?? UIApplication.shared.preferredContentSizeCategory
        let key = DisplayFontKey(style: style, category: category)
        if let font = displayFonts[key] { return font }
        let base = BrandFont.nativeFont(size: style.size, weight: style.weight)
        let font = UIFontMetrics(forTextStyle: style.textStyle).scaledFont(
            for: base,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: category)
        )
        displayFonts[key] = font
        return font
    }

    private struct DisplayFontKey: Hashable {
        let style: DisplayStyle
        let category: UIContentSizeCategory
    }

    /// Cascade lists are not free, so each heading is built once per size.
    private static var displayFonts: [DisplayFontKey: UIFont] = [:]

    private static let standardTextSize = UITraitCollection(preferredContentSizeCategory: .large)
    #else
    /// The system font of `style`, as SwiftUI's `.font(.style)` or, with a
    /// weight, `.font(.style.weight(weight))`.
    static func text(_ style: AppTextStyle, weight: Weight? = nil) -> NSFont {
        let preferred = NSFont.preferredFont(forTextStyle: style.platformStyle)
        guard let weight else { return preferred }
        return .systemFont(ofSize: preferred.pointSize, weight: weight)
    }

    /// A Poppins heading, as SwiftUI's `displayFont(_:)`. A Mac has no
    /// Dynamic Type, so it keeps its size.
    static func display(_ style: DisplayStyle) -> NSFont {
        if let font = displayFonts[style] { return font }
        let font = BrandFont.nativeFont(size: style.size, weight: style.weight)
        displayFonts[style] = font
        return font
    }

    /// Cascade lists are not free, so each heading is built once.
    private static var displayFonts: [DisplayStyle: NSFont] = [:]
    #endif
}
