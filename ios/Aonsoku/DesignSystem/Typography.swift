import Perception
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

extension View {
    /// Sets a Poppins heading font.
    func displayFont(_ style: DisplayStyle) -> some View {
        modifier(DisplayFontModifier(style: style))
    }
}

private struct DisplayFontModifier: ViewModifier {
    let style: DisplayStyle

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content.font(DisplayFontCache.font(style, dynamicTypeSize))
        }
    }
}

/// Builds each style once per text size; cascade lists are not free.
private enum DisplayFontCache {
    private struct Key: Hashable {
        let style: DisplayStyle
        let size: DynamicTypeSize
    }

    private static var fonts: [Key: Font] = [:]

    static func font(_ style: DisplayStyle, _ size: DynamicTypeSize) -> Font {
        let key = Key(style: style, size: size)
        if let font = fonts[key] {
            return font
        }
        #if canImport(UIKit)
        let native = BrandFont.uiFont(
            size: style.size,
            weight: style.weight,
            relativeTo: style.textStyle,
            category: UIContentSizeCategory(size)
        )
        #else
        let native = BrandFont.nativeFont(size: style.size, weight: style.weight)
        #endif
        let font = Font(native)
        fonts[key] = font
        return font
    }
}
