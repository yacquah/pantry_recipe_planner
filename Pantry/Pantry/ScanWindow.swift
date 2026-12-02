import CoreGraphics

/// Where on the screen a barcode has to be to get read.
///
/// The camera sees far more than anyone means to scan. On a full shelf, a
/// reader that accepts any barcode in view picks up the jar beside the one
/// you are holding, so the reading area is cut down to a box, and the box is
/// drawn on screen so you know where to aim.
///
/// Wide and short, because that is the shape of a barcode: a box that fits
/// one tightly has little room left over for a neighbour's.
///
/// This one function decides both what is drawn and what is read. If the
/// outline and the reading area came from two calculations, they would drift
/// apart one tweak at a time, and the app would read codes outside the box
/// it showed, or ignore codes inside it.
///
/// `nonisolated` for the same reason as ScanGuard: it is arithmetic on a
/// size, with no reason to wait for the main thread.
nonisolated enum ScanWindow {

    /// Most of the width, so a barcode held at a comfortable distance fits...
    /// Widened from 80% and 340 pt after the first test in a real kitchen:
    /// the narrower box worked, but asked for slightly more careful aim.
    static let widthFraction: CGFloat = 0.88
    /// ...but not all of it on a big phone, where the full width would let
    /// in the next item along the shelf again.
    static let maxWidth: CGFloat = 375
    /// Height as a share of the width. An EAN-13 with its digits is roughly
    /// 3:2, and a little slack over that keeps aiming easy without making
    /// room for a second code.
    static let heightToWidth: CGFloat = 0.4
    /// Where the box's centre sits, as a share of the height. A little above
    /// the middle, where the eye goes first, and clear of the buttons along
    /// the bottom.
    static let centreFraction: CGFloat = 0.42

    static let cornerRadius: CGFloat = 16

    /// The box for a screen of `size`, in that screen's own coordinates.
    ///
    /// Empty when there is no size yet. SwiftUI can lay a view out at zero
    /// before its real size arrives, and an empty box is the honest answer
    /// to "where should I read?" when nothing is on screen.
    static func rect(in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }

        let width = min(size.width * widthFraction, maxWidth)
        // Never taller than the screen, which only matters for a phone held
        // sideways with the keyboard up.
        let height = min(width * heightToWidth, size.height)
        let x = (size.width - width) / 2
        // Clamped so the box never hangs off the top or the bottom.
        let y = min(max(size.height * centreFraction - height / 2, 0), size.height - height)

        return CGRect(x: x, y: y, width: width, height: height)
    }
}
