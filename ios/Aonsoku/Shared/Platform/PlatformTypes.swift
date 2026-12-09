import AonsokuKit
import CoreGraphics

#if canImport(UIKit)
import UIKit

typealias PlatformViewController = UIViewController
typealias PlatformWindow = UIWindow
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
typealias PlatformFontDescriptor = UIFontDescriptor
typealias PlatformEdgeInsets = UIEdgeInsets
typealias PlatformBezierPath = UIBezierPath
#elseif canImport(AppKit)
import AppKit

typealias PlatformViewController = NSViewController
typealias PlatformWindow = NSWindow
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
typealias PlatformFontDescriptor = NSFontDescriptor
typealias PlatformEdgeInsets = NSEdgeInsets
typealias PlatformBezierPath = NSBezierPath
#endif

// `PlatformView` and `PlatformImage` come from AonsokuKit
// (`Platform/PlatformTypes.swift`); redeclaring them here would shadow them.

extension PlatformColor {
    /// An sRGB color from a theme or cover color.
    nonisolated convenience init(_ rgb: RGBColor, alpha: CGFloat = 1) {
        #if canImport(UIKit)
        self.init(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: alpha)
        #else
        self.init(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: alpha)
        #endif
    }
}
