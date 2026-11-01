import Foundation

/// Decides what to do when the camera sees a barcode it has seen before.
///
/// A camera does not know that you have finished with something. Save the
/// Cheerios, the scanner resumes, and the box is still sitting in front of
/// the lens — so the very next thing it reports is Cheerios, again. Taken at
/// face value that is a second box nobody bought. Ignored forever, it is the
/// second box somebody did buy and now cannot add.
///
/// The rule in between: straight after a save, that same product is held
/// back until it leaves the frame or three seconds pass, whichever comes
/// first. After that it is not refused but questioned — "Cheerios again?" —
/// because by then it is just as likely to be a genuine second one. Any
/// other product goes straight through; a different barcode is never an
/// echo of the last one.
///
/// A plain value with no camera in it, and the clock passed in rather than
/// read, so every one of those sentences can be checked by a test that runs
/// in microseconds instead of one that waits three real seconds.
///
/// `nonisolated` because the app makes everything main-actor by default, and
/// nothing here needs the main thread: it is arithmetic on two strings and a
/// date.
nonisolated struct ScanGuard {

    enum Verdict: Equatable {
        /// New to this session, or a different product from the last one.
        case accept
        /// The echo of something just saved or just turned down. Drop it.
        case ignore
        /// The last thing saved, seen again on purpose. Ask first.
        case confirmRepeat
    }

    /// Long enough to put a box down and reach for the next one; short enough
    /// that a deliberate second scan of the same thing is not swallowed.
    static let quietPeriod: TimeInterval = 3

    /// The most recently saved key. Only the most recent: a product saved
    /// three items ago is ordinary shopping by now, not a double scan.
    private var lastSaved: String?

    /// The key being held back, and since when.
    private var held: (key: String, since: Date)?

    /// A product just went into the ledger. Hold it back, and remember it so
    /// a later sighting asks before adding another.
    mutating func saved(_ key: String, at now: Date) {
        lastSaved = key
        held = (key, now)
    }

    /// A sighting was turned away — "Not this one", or "Scan again" on the
    /// form. Held back the same way, so the box that is still in front of the
    /// lens does not reopen the question the moment the camera resumes. What
    /// it does NOT do is forget what was saved: if it comes back later, it is
    /// still a repeat.
    mutating func dismissed(_ key: String, at now: Date) {
        held = (key, now)
    }

    /// The scanner lost sight of this product. That is the signal the quiet
    /// period was standing in for, so it ends the hold at once.
    mutating func leftFrame(_ key: String) {
        if held?.key == key { held = nil }
    }

    /// What to do with a sighting of `key` at `now`.
    mutating func evaluate(_ key: String, at now: Date) -> Verdict {
        if let held, held.key == key {
            if now.timeIntervalSince(held.since) < Self.quietPeriod {
                return .ignore
            }
            // Expired: drop it, so the decision below is made afresh.
            self.held = nil
        }
        return key == lastSaved ? .confirmRepeat : .accept
    }
}
