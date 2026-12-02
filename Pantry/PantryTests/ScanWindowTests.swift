import Testing
import CoreGraphics
@testable import Pantry

/// The box a barcode has to be inside to be read.
///
/// The same rectangle is drawn on screen and handed to the scanner as its
/// reading area, so a box in the wrong place is not a cosmetic bug: the app
/// would read codes the person was not aiming at, or ignore the one they
/// were. These pin its shape on the screens it will actually meet.
@Suite("ScanWindow")
struct ScanWindowTests {

    /// Smallest current iPhone, a 6.1" model, the largest Pro Max — and the
    /// same three turned sideways.
    private let portraits: [CGSize] = [
        CGSize(width: 375, height: 667),
        CGSize(width: 393, height: 852),
        CGSize(width: 440, height: 956),
    ]
    private var screens: [CGSize] {
        portraits + portraits.map { CGSize(width: $0.height, height: $0.width) }
    }

    @Test("the box always fits on the screen")
    func fitsOnScreen() {
        for size in screens {
            let box = ScanWindow.rect(in: size)
            #expect(CGRect(origin: .zero, size: size).contains(box), "\(size)")
            #expect(!box.isEmpty, "\(size)")
        }
    }

    @Test("wide and short, the shape of a barcode")
    func barcodeShaped() {
        for size in screens {
            let box = ScanWindow.rect(in: size)
            #expect(box.width > box.height * 2, "\(size)")
        }
    }

    @Test("centred side to side")
    func centredHorizontally() {
        for size in screens {
            let box = ScanWindow.rect(in: size)
            #expect(abs(box.midX - size.width / 2) < 0.5, "\(size)")
        }
    }

    /// Clear of the buttons along the bottom, where the eye goes first.
    @Test("a little above the middle in portrait")
    func aboveMiddle() {
        for size in portraits {
            let box = ScanWindow.rect(in: size)
            #expect(box.midY < size.height / 2, "\(size)")
        }
    }

    /// Most of a Pro Max's width, turned sideways, would take in the next jar.
    @Test("never wider than the cap, however big the screen")
    func widthCap() {
        for size in screens {
            #expect(ScanWindow.rect(in: size).width <= ScanWindow.maxWidth, "\(size)")
        }
        #expect(ScanWindow.rect(in: CGSize(width: 1024, height: 1366)).width == ScanWindow.maxWidth)
    }

    /// SwiftUI can lay a view out at zero before its real size arrives. An
    /// empty box is what the scanner is told then, which it reads as "not
    /// yet", rather than a box at the origin it would really search.
    @Test("no screen size yet, no box")
    func zeroSize() {
        #expect(ScanWindow.rect(in: .zero).isEmpty)
    }
}
