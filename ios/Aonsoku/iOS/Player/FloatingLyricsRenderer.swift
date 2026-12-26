import AonsokuKit
import CoreMedia
import CoreVideo
import UIKit

/// Draws the floating lyrics strip into the video frames Picture in Picture
/// shows: the line over its translation or the song, centered on the
/// player's color. A line too long even when set smaller slides past while
/// it is sung; a new line fades in from below as the last one leaves.
@MainActor
final class FloatingLyricsRenderer {
    /// The strip in points; the system scales it to the window's width.
    static let size = CGSize(width: 380, height: 72)
    static let scale: CGFloat = 3
    static let transitionDuration: TimeInterval = 0.3

    private static let inset: CGFloat = 18
    private static let rise: CGFloat = 10
    private static let mainSize: CGFloat = 24
    private static let smallestMainSize: CGFloat = 17
    private static let subSize: CGFloat = 13
    private static let lineGap: CGFloat = 3

    /// One text of the strip, set at the size it is drawn in.
    private struct Block {
        let text: NSAttributedString
        let size: CGSize

        init(_ string: String, font: UIFont, alpha: CGFloat) {
            text = NSAttributedString(string: string, attributes: [
                .font: font, .foregroundColor: UIColor.white.withAlphaComponent(alpha),
            ])
            let bounds = text.size()
            size = CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
        }
    }

    private struct Layout {
        let content: FloatingLyricsText
        let main: Block
        let sub: Block?

        /// What does not fit beside the insets.
        var overflow: CGFloat { max(main.size.width - FloatingLyricsRenderer.textWidth, 0) }
    }

    private static var textWidth: CGFloat { size.width - inset * 2 }

    private var pool: CVPixelBufferPool?
    private var format: CMVideoFormatDescription?
    private var shown: Layout?
    private var leaving: Layout?

    /// Shows `content` from the next frame on, over the text before it.
    func setContent(_ content: FloatingLyricsText) {
        guard shown?.content != content else { return }
        leaving = shown
        shown = Self.layout(content)
    }

    /// Whether the line slides, and so needs a frame at every tick.
    func slides(at position: TimeInterval) -> Bool {
        guard let shown, shown.overflow > 0, let span = shown.content.span else { return false }
        return position < Self.slide(shown, span: span).upperBound
    }

    private static func layout(_ content: FloatingLyricsText) -> Layout {
        var main = Block(content.primary, font: mainFont(mainSize), alpha: 1)
        if main.size.width > textWidth {
            let fitting = max(floor(mainSize * textWidth / main.size.width), smallestMainSize)
            main = Block(content.primary, font: mainFont(fitting), alpha: 1)
        }
        let second = content.translation ?? content.caption
        let sub = second.isEmpty ? nil : Block(second, font: .systemFont(ofSize: subSize, weight: .medium), alpha: 0.65)
        return Layout(content: content, main: main, sub: sub)
    }

    private static func mainFont(_ size: CGFloat) -> UIFont { .systemFont(ofSize: size, weight: .semibold) }

    /// When a long line slides: from a moment after it begins until just
    /// before it ends, but no slower than it can be read.
    private static func slide(_ layout: Layout, span: ClosedRange<TimeInterval>) -> ClosedRange<TimeInterval> {
        let duration = min(span.upperBound - span.lowerBound, 3 + Double(layout.overflow) / 30)
        return (span.lowerBound + duration * 0.15)...(span.lowerBound + duration * 0.85)
    }

    // MARK: Frames

    /// The frame for `position` in the song, `transition` (0...1) of the way
    /// from the text before. nil when no buffer could be made.
    func frame(position: TimeInterval, transition: Double, fill: UIColor, reduceMotion: Bool) -> CMSampleBuffer? {
        if transition >= 1 { leaving = nil }
        guard let buffer = makeBuffer() else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        if let context {
            // UIKit draws from the top left.
            context.translateBy(x: 0, y: CGFloat(context.height))
            context.scaleBy(x: Self.scale, y: -Self.scale)
            UIGraphicsPushContext(context)
            fill.setFill()
            UIRectFill(CGRect(origin: .zero, size: Self.size))
            let eased = 1 - pow(1 - min(max(transition, 0), 1), 3)
            let rise = reduceMotion ? 0 : Self.rise
            if let leaving {
                draw(leaving, in: context, position: position, offset: -rise * eased, alpha: 1 - eased)
            }
            if let shown {
                let isAlone = leaving == nil
                draw(
                    shown, in: context, position: position,
                    offset: isAlone ? 0 : rise * (1 - eased), alpha: isAlone ? 1 : eased
                )
            }
            UIGraphicsPopContext()
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return context == nil ? nil : sample(buffer, position: position)
    }

    private func draw(_ layout: Layout, in context: CGContext, position: TimeInterval, offset: CGFloat, alpha: CGFloat) {
        guard alpha > 0 else { return }
        context.saveGState()
        context.setAlpha(alpha)
        // The two texts fade as one picture.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        let subHeight = layout.sub.map { $0.size.height + Self.lineGap } ?? 0
        var y = (Self.size.height - layout.main.size.height - subHeight) / 2 + offset
        draw(layout.main, y: y, slid: slid(layout, position: position))
        y += layout.main.size.height + Self.lineGap
        if let sub = layout.sub { draw(sub, y: y, slid: nil) }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// How far a long line has slid; nil for one that stands.
    private func slid(_ layout: Layout, position: TimeInterval) -> CGFloat? {
        guard layout.overflow > 0, let span = layout.content.span else { return nil }
        let slide = Self.slide(layout, span: span)
        let length = max(slide.upperBound - slide.lowerBound, 0.01)
        return layout.overflow * CGFloat(min(max((position - slide.lowerBound) / length, 0), 1))
    }

    /// Centers a text that fits, slides one that moves and cuts off others.
    private func draw(_ block: Block, y: CGFloat, slid: CGFloat?) {
        if let slid {
            block.text.draw(at: CGPoint(x: Self.inset - slid, y: y))
            return
        }
        let width = min(block.size.width, Self.textWidth)
        block.text.draw(
            with: CGRect(x: (Self.size.width - width) / 2, y: y, width: width, height: block.size.height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil
        )
    }

    // MARK: Buffers

    private func makeBuffer() -> CVPixelBuffer? {
        if pool == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: Int(Self.size.width * Self.scale),
                kCVPixelBufferHeightKey: Int(Self.size.height * Self.scale),
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                // The system's window draws the buffers from another process.
                kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            ]
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        }
        guard let pool else { return nil }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        return buffer
    }

    private func sample(_ buffer: CVPixelBuffer, position: TimeInterval) -> CMSampleBuffer? {
        if format == nil {
            CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format
            )
        }
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMTime(seconds: position, preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample
        )
        // Shown as it comes: the strip is drawn for now, not ahead of time.
        if let sample,
           let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }
}
