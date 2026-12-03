import AppKit
import SwiftUI

/// The Mac counterpart of the iOS `LyricsText`: a wrapping label measured and
/// drawn at one explicit width.
@MainActor
struct LyricsTextLayout {
    let text: String
    let font: NSFont
    let width: CGFloat
    var lineSpacing: CGFloat = 0

    private var attributedText: NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineSpacing = lineSpacing
        return NSAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.white,
        ])
    }

    func configure(_ label: NSTextField) {
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.cell?.wraps = true
        label.cell?.isScrollable = false
        label.attributedStringValue = attributedText
    }

    var height: CGFloat {
        guard width > 0, !text.isEmpty else { return 0 }
        let label = NSTextField(wrappingLabelWithString: "")
        configure(label)
        return ceil(label.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
    }
}

/// Clicks belong to the line's button, as on iOS, where the label takes none.
private final class LyricsLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct LyricsText: NSViewRepresentable {
    let layout: LyricsTextLayout

    func makeNSView(context: Context) -> NSTextField {
        let label = LyricsLabel(wrappingLabelWithString: "")
        label.isSelectable = false
        label.drawsBackground = false
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        layout.configure(label)
        return label
    }

    func updateNSView(_ label: NSTextField, context: Context) {
        layout.configure(label)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        CGSize(width: layout.width, height: layout.height)
    }
}
