import Testing
import Foundation
@testable import Pantry

/// The rule that stops one box of Cheerios becoming two.
///
/// Every check hands the guard its own clock. Three seconds is the whole
/// point of the rule, and a test that slept through them would take three
/// seconds to say what this says in microseconds — and would still be
/// guessing about what "three seconds later" meant on a busy machine.
@Suite("ScanGuard")
struct ScanGuardTests {

    private let cheerios = "0016000275287"
    private let nutella = "3017620422003"
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    private func at(_ seconds: TimeInterval) -> Date {
        start.addingTimeInterval(seconds)
    }

    @Test("the first scan of a session goes straight through")
    func firstScan() {
        var scanGuard = ScanGuard()
        #expect(scanGuard.evaluate(cheerios, at: start) == .accept)
    }

    /// The camera resumes after a save with the box still in front of it.
    /// That sighting is an echo, not a second box.
    @Test("the item just saved is ignored for three seconds")
    func ignoredWithinQuietPeriod() {
        var scanGuard = ScanGuard()
        scanGuard.saved(cheerios, at: start)

        #expect(scanGuard.evaluate(cheerios, at: at(0.2)) == .ignore)
        #expect(scanGuard.evaluate(cheerios, at: at(2.9)) == .ignore)
    }

    /// An ignored sighting must not restart the clock, and something else
    /// leaving the frame must not end the hold — only this item leaving does.
    @Test("it stays ignored while it is still in frame")
    func ignoredWhileInFrame() {
        var scanGuard = ScanGuard()
        scanGuard.saved(cheerios, at: start)

        #expect(scanGuard.evaluate(cheerios, at: at(0.5)) == .ignore)
        scanGuard.leftFrame(nutella)
        #expect(scanGuard.evaluate(cheerios, at: at(1.5)) == .ignore)
        #expect(scanGuard.evaluate(cheerios, at: at(2.5)) == .ignore)
    }

    /// Out of shot and back again is deliberate — maybe a genuine second box.
    /// So it is asked about, not added and not refused.
    @Test("once it has left the frame, the same item asks before adding")
    func repeatAfterLeavingFrame() {
        var scanGuard = ScanGuard()
        scanGuard.saved(cheerios, at: start)
        scanGuard.leftFrame(cheerios)

        #expect(scanGuard.evaluate(cheerios, at: at(0.5)) == .confirmRepeat,
                "leaving the frame ends the hold, however soon it comes back")
    }

    @Test("after three seconds, the same item asks before adding")
    func repeatAfterQuietPeriod() {
        var scanGuard = ScanGuard()
        scanGuard.saved(cheerios, at: start)

        #expect(scanGuard.evaluate(cheerios, at: at(ScanGuard.quietPeriod)) == .confirmRepeat)
        #expect(scanGuard.evaluate(cheerios, at: at(10)) == .confirmRepeat,
                "and keeps asking: it is still the last thing saved")
    }

    /// A different barcode is never an echo of the last one, so it is never
    /// made to wait.
    @Test("a different item is accepted immediately")
    func differentKeyAccepted() {
        var scanGuard = ScanGuard()
        scanGuard.saved(cheerios, at: start)

        #expect(scanGuard.evaluate(nutella, at: at(0.1)) == .accept)
    }

    /// "Scan again" on something never saved: held back long enough for the
    /// box still in shot not to reopen the form, then treated as new — it
    /// was never in the ledger, so there is nothing to repeat.
    @Test("a discarded scan is held back, but is not a repeat")
    func dismissedIsNotARepeat() {
        var scanGuard = ScanGuard()
        scanGuard.dismissed(nutella, at: start)

        #expect(scanGuard.evaluate(nutella, at: at(1)) == .ignore)
        #expect(scanGuard.evaluate(nutella, at: at(4)) == .accept)
    }

    /// "Not this one" turns away a sighting, not the memory of the save.
    @Test("declining a repeat does not forget what was saved")
    func declinedRepeatStillARepeat() {
        var scanGuard = ScanGuard()
        scanGuard.saved(cheerios, at: start)
        #expect(scanGuard.evaluate(cheerios, at: at(5)) == .confirmRepeat)

        scanGuard.dismissed(cheerios, at: at(5))
        #expect(scanGuard.evaluate(cheerios, at: at(6)) == .ignore)
        scanGuard.leftFrame(cheerios)
        #expect(scanGuard.evaluate(cheerios, at: at(7)) == .confirmRepeat)
    }
}
