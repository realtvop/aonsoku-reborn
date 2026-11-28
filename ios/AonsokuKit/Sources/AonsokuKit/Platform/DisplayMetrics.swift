import CoreGraphics
import Foundation
import os

#if canImport(UIKit)
import UIKit
#endif

/// The display immersive artwork is made for. Main thread.
enum PlatformDisplay {
    #if canImport(UIKit)
    private static var screen: UIScreen {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
            ?? UIScreen.main
    }
    #endif

    /// Its native pixels, in its native orientation.
    static var nativeSize: CGSize {
        #if canImport(UIKit)
        screen.nativeBounds.size
        #else
        let display = CGMainDisplayID()
        return CGSize(width: CGDisplayPixelsWide(display), height: CGDisplayPixelsHigh(display))
        #endif
    }

    /// The display as size records and diagnostics name it.
    static var name: String {
        #if canImport(UIKit)
        let screen = screen
        return "\(Int(screen.nativeBounds.width))x\(Int(screen.nativeBounds.height))@\(screen.nativeScale)"
        #else
        let size = nativeSize
        return "\(Int(size.width))x\(Int(size.height))"
        #endif
    }

    /// What a size the system once asked for stays valid for: this device,
    /// its system and its display.
    static var recordScope: String {
        #if canImport(UIKit)
        let device = UIDevice.current.identifierForVendor?.uuidString ?? UIDevice.current.model
        return device + "-" + UIDevice.current.systemVersion + "-" + name
        #else
        return "mac-" + ProcessInfo.processInfo.operatingSystemVersionString + "-" + name
        #endif
    }
}

enum PlatformMemory {
    /// What the process may still allocate, in bytes; 0 where the system
    /// sets no limit to ask for.
    static var available: UInt64 {
        #if os(iOS)
        UInt64(os_proc_available_memory())
        #else
        0
        #endif
    }
}
