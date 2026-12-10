import CoreGraphics

/// Where a cover sits in its square box: whole and centered, as large as it
/// fits, so a cover that is not square leaves the box's fill around it, as
/// `ArtworkImage` and the web player draw it. Round covers (artists) fill
/// their circle instead.
enum ArtworkFit {
    /// The frame of a cover of `imageSize` inside `bounds`.
    static func frame(of imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
    }

    /// The fitted cover's own corner radius: the box's, at most half its
    /// shorter side.
    static func cornerRadius(_ boxRadius: CGFloat, for frame: CGRect) -> CGFloat {
        max(min(boxRadius, min(frame.width, frame.height) / 2), 0)
    }
}
