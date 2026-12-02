import SwiftUI
import UIKit
import AVFoundation
import Vision
import VisionKit
import PantryCore

/// Scanning, from the camera prompt to the list of what was added.
///
/// A loop, because nobody unpacks one item: scan, check, save, next. Each
/// save lands on its own, so putting the phone down halfway through loses
/// nothing — the session list at the end is a receipt, not a commit.
///
/// The screen is made of two layers. Underneath is where codes come from:
/// the camera, or a number field for when there is no camera to use. On top
/// is what is happening to the current code — being looked up, being
/// reviewed, being questioned as a repeat. The review form is a sheet over
/// the paused camera, so cancelling it puts you straight back where you were.
struct ScanFlow: View {
    let store: PantryStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    /// Where codes come from.
    enum Input: Equatable {
        case camera
        /// The number field, and why it is the number field — which decides
        /// what the screen says about it.
        case keyboard(Reason)

        enum Reason {
            /// This device has no scanner VisionKit can drive: the simulator,
            /// or hardware without the Neural Engine it needs.
            case unsupported
            /// The camera was working and then stopped (another app took it,
            /// or a restriction arrived mid-session).
            case unavailable
            /// The person chose to type: "Not now", or "Type the number instead".
            case chosen
        }
    }

    enum Phase {
        /// Our own explanation, before iOS shows its one-time prompt.
        case explaining
        /// Camera access refused or restricted.
        case denied
        /// Waiting for a code, from whichever input is current.
        case scanning
        case lookingUp
        case reviewing(BarcodeDraft)
        /// The last thing saved, seen again. Asking before adding another.
        case confirmingRepeat(Sighting)
        /// The form is closing on the way out. `finish()` runs once it has
        /// gone, so the screen is never dismissed out from under a sheet.
        case leaving
        /// The receipt. Only reached if something was saved.
        case summary
    }

    /// A code the camera reported, held while the person decides about it.
    struct Sighting {
        let raw: String
        let symbology: Barcode.Symbology
        let key: String
        let name: String
    }

    @State private var input: Input
    @State private var phase: Phase

    @State private var session: [SessionEntry] = []
    @State private var scanGuard = ScanGuard()

    /// The keyboard panel over the camera, when someone would rather type.
    @State private var typing = false
    @State private var typed = ""
    @FocusState private var fieldFocused: Bool

    @State private var invalidCode = false
    @State private var toast: String?
    @State private var torchOn = false
    /// Bumped on every accepted camera read; the haptic fires on the change.
    @State private var detections = 0
    @State private var lookupTask: Task<Void, Never>?

    init(store: PantryStore) {
        self.store = store
        let (input, phase) = Self.startingPoint()
        _input = State(initialValue: input)
        _phase = State(initialValue: phase)
    }

    /// Where to begin, decided before anything is drawn so the screen never
    /// flashes a camera it is about to take away.
    ///
    /// Support is checked before permission. A device that cannot scan has
    /// no use for camera access, and asking for it anyway would spend iOS's
    /// one prompt on nothing.
    private static func startingPoint() -> (Input, Phase) {
        guard DataScannerViewController.isSupported else {
            return (.keyboard(.unsupported), .scanning)
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:    return (.camera, .scanning)
        case .notDetermined: return (.camera, .explaining)
        default:             return (.camera, .denied)   // .denied, .restricted
        }
    }

    var body: some View {
        ZStack {
            switch phase {
            case .explaining:
                CameraExplainer(onContinue: askForCamera, onNotNow: { useKeyboard() })
                    .overlay(alignment: .topLeading) { closeButton.padding(.horizontal) }
            case .denied:
                CameraDenied(onOpenSettings: openSettings, onType: { useKeyboard() })
                    .overlay(alignment: .topLeading) { closeButton.padding(.horizontal) }
            case .summary:
                SessionSummary(entries: session) { dismiss() }
            case .scanning, .lookingUp, .reviewing, .confirmingRepeat, .leaving:
                inputLayer
            }
        }
        .sheet(item: reviewing, onDismiss: {
            if case .leaving = phase { finish() }
        }) { draft in
            CaptureSheet(
                store: store,
                reviewing: draft,
                onCancel: { phase = .leaving },
                onScanAgain: scanAgain,
                onSaved: saved
            )
            // Only the form's own buttons may close it. A swipe would leave
            // nobody sure whether the item was saved.
            .interactiveDismissDisabled()
        }
        .alert(repeatTitle, isPresented: confirmingRepeat) {
            Button("Add another") { addAnother() }
            Button("Not this one", role: .cancel) { declineRepeat() }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: detections)
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            toast = nil
        }
        .onChange(of: scenePhase) { _, now in
            // Back from Settings with the camera switched on: pick it up
            // without making the person close and reopen the screen.
            if now == .active, case .denied = phase,
               AVCaptureDevice.authorizationStatus(for: .video) == .authorized {
                input = .camera
                phase = .scanning
            }
        }
        .onDisappear {
            lookupTask?.cancel()
            setTorch(false)
        }
    }

    // MARK: - Layers

    @ViewBuilder
    private var inputLayer: some View {
        switch input {
        case .camera:
            cameraLayer
        case .keyboard(let reason):
            keyboardLayer(reason)
        }
    }

    /// The camera fills the screen, edge to edge; the controls on top of it
    /// stay inside the safe area, clear of the notch and the home indicator.
    private var cameraLayer: some View {
        ZStack {
            // One reading of the screen's size feeds both the outline and the
            // scanner's reading area, so ScanWindow is asked once and the box
            // you aim at is exactly the box that gets read.
            GeometryReader { geometry in
                let window = ScanWindow.rect(in: geometry.size)
                ZStack {
                    BarcodeScanner(
                        isRunning: cameraShouldRun,
                        regionOfInterest: window,
                        onSighting: sighted,
                        onLeftFrame: { raw, symbology in
                            if let key = Barcode.normalize(raw, symbology: symbology) {
                                scanGuard.leftFrame(key)
                            }
                        },
                        onUnavailable: {
                            setTorch(false)
                            input = .keyboard(.unavailable)
                        }
                    )
                    ScanWindowOverlay(screen: geometry.size, window: window, showsHint: !typing)
                }
            }
            .ignoresSafeArea()

            statusOverlay

            VStack {
                topBar(onDark: true)
                Spacer()
                VStack(spacing: 12) {
                    if typing {
                        entryCard(canReturnToCamera: true)
                    } else {
                        if invalidCode {
                            // A misread from the camera. Rare — VisionKit
                            // checks most check digits itself — but said
                            // here rather than silently dropped.
                            invalidMessage
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: .capsule)
                        }
                        Button {
                            // The camera pauses while the field is open, so
                            // the torch goes off with it.
                            setTorch(false)
                            typing = true
                            fieldFocused = true
                        } label: {
                            Label("Type the number instead", systemImage: "keyboard")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.black.opacity(0.6))
                        .accessibilityIdentifier("type-number")
                    }
                }
                .padding()
            }
        }
    }

    private func keyboardLayer(_ reason: Input.Reason) -> some View {
        VStack(spacing: 16) {
            topBar(onDark: false)
            Spacer()
            Image(systemName: "number")
                .font(.system(size: 44))
                .foregroundStyle(.tint)
            Text("Type the barcode number")
                .font(.title2.weight(.semibold))
            Text(note(for: reason))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
            entryCard(canReturnToCamera: reason == .chosen && DataScannerViewController.isSupported)
                .padding(.horizontal)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .overlay { statusOverlay }
        .onAppear { fieldFocused = true }
    }

    private func note(for reason: Input.Reason) -> String {
        switch reason {
        case .unsupported:
            "This device can't read barcodes with its camera. The digits "
                + "printed under the bars work just as well."
        case .unavailable:
            "The camera stopped. The digits printed under the bars work just as well."
        case .chosen:
            "The digits printed under the bars."
        }
    }

    /// Close on the left, the running count in the middle, the torch on the
    /// right — the three things worth knowing at a glance mid-scan.
    private func topBar(onDark: Bool) -> some View {
        HStack {
            closeButton

            Spacer()

            if !session.isEmpty {
                Text("\(session.count) saved")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.thinMaterial, in: .capsule)
                    .accessibilityIdentifier("saved-count")
            }

            Spacer()

            if case .camera = input, Torch.isAvailable, !typing {
                Button {
                    setTorch(!torchOn)
                } label: {
                    Image(systemName: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel(torchOn ? "Turn flashlight off" : "Turn flashlight on")
            } else {
                // Keeps the count centred when there is no torch to show.
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .foregroundStyle(onDark ? .white : .primary)
        .padding(.horizontal)
        .background {
            if onDark {
                LinearGradient(colors: [.black.opacity(0.5), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
        }
    }

    private var closeButton: some View {
        Button {
            finish()
        } label: {
            Image(systemName: "xmark")
                .font(.body.weight(.semibold))
                .frame(width: 44, height: 44)
        }
        .accessibilityLabel("Close")
        .accessibilityIdentifier("close-scan")
    }

    /// What is happening to the current code, over whichever input is live.
    @ViewBuilder
    private var statusOverlay: some View {
        VStack {
            if let toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .padding(.top, 64)
            }
            Spacer()
            if case .lookingUp = phase, input == .camera, !typing {
                ProgressView("Looking up…")
                    .padding(20)
                    .background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
            Spacer()
        }
        .animation(.default, value: toast)
        // Nothing in here is a control, so touches go through to the
        // camera and the field underneath.
        .allowsHitTesting(false)
    }

    /// The number field and its button. The same lookup the camera feeds,
    /// with the symbology unknown — a person typing digits cannot say which
    /// pattern of bars they came from, and `Barcode.normalize` is built to
    /// work without it.
    private func entryCard(canReturnToCamera: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Barcode number", text: $typed)
                    .keyboardType(.numberPad)
                    .font(.title3.monospacedDigit())
                    .focused($fieldFocused)
                    .accessibilityIdentifier("barcode-field")
                    .onChange(of: typed) { invalidCode = false }

                if case .lookingUp = phase {
                    ProgressView().accessibilityLabel("Looking up…")
                } else {
                    Button("Look up") { lookUp(typed, symbology: .unknown, fromCamera: false) }
                        .buttonStyle(.borderedProminent)
                        .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("look-up")
                }
            }

            if invalidCode {
                invalidMessage
            }

            if canReturnToCamera {
                Button("Use the camera") { useCamera() }
                    .font(.subheadline)
            }
        }
        .padding()
        .background(.regularMaterial, in: .rect(cornerRadius: 16))
    }

    private var invalidMessage: some View {
        Label("That doesn't look like a complete barcode — check the digits",
              systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline)
            .foregroundStyle(.orange)
    }

    // MARK: - Getting a code

    /// The scanner runs only while it is the thing being looked at. Paused
    /// for the lookup and the review, so the next box in shot cannot pull
    /// the form out from under someone mid-sentence; kept running during
    /// the repeat question, because restarting it would report the box that
    /// prompted the question all over again.
    private var cameraShouldRun: Bool {
        guard !typing else { return false }
        switch phase {
        case .scanning, .confirmingRepeat: return true
        default: return false
        }
    }

    /// The camera saw a barcode.
    private func sighted(_ raw: String, _ symbology: Barcode.Symbology) {
        guard case .scanning = phase, !typing else { return }
        guard let key = Barcode.normalize(raw, symbology: symbology) else {
            invalidCode = true
            return
        }
        switch scanGuard.evaluate(key, at: .now) {
        case .ignore:
            return
        case .confirmRepeat:
            let name = session.last { $0.key == key }?.name ?? "This"
            phase = .confirmingRepeat(Sighting(raw: raw, symbology: symbology, key: key, name: name))
        case .accept:
            lookUp(raw, symbology: symbology, fromCamera: true)
        }
    }

    /// Typed codes skip the guard. It exists because a camera keeps seeing
    /// a box nobody meant to scan twice; a number somebody typed out by hand
    /// was meant, every time.
    private func lookUp(_ raw: String, symbology: Barcode.Symbology, fromCamera: Bool) {
        invalidCode = false
        setTorch(false)
        if fromCamera { detections += 1 }
        phase = .lookingUp

        lookupTask = Task {
            let draft = await store.lookUp(barcode: raw, symbology: symbology)
            // Closed while the request was in flight. The answer is no
            // longer wanted, and must not reopen a screen that has gone.
            guard !Task.isCancelled else { return }
            if case .invalid = draft {
                invalidCode = true
                phase = .scanning
            } else {
                phase = .reviewing(draft)
            }
        }
    }

    // MARK: - Permission

    /// Asks iOS for the camera, now that the explainer has said why.
    ///
    /// iOS asks for camera access exactly once. A refusal given to a bare
    /// system prompt — before the person knows what the camera is for —
    /// cannot be asked again; it can only be undone in Settings, which
    /// almost nobody does. It is the same reasoning PantryStore uses to
    /// defer the notification prompt until there is something to notify
    /// about (`syncNotifications`): spend the one question when it has a
    /// visible reason behind it.
    private func askForCamera() {
        Task {
            if await AVCaptureDevice.requestAccess(for: .video) {
                input = .camera
                phase = .scanning
            } else {
                phase = .denied
            }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    private func useKeyboard() {
        setTorch(false)
        if case .camera = input { input = .keyboard(.chosen) }
        typing = false
        phase = .scanning
    }

    /// Back from typing to the camera, through the explainer or the
    /// Settings screen if permission still needs either.
    private func useCamera() {
        typing = false
        fieldFocused = false
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            input = .camera
            phase = .scanning
        case .notDetermined:
            input = .camera
            phase = .explaining
        default:
            input = .camera
            phase = .denied
        }
    }

    // MARK: - After the review

    private func saved(_ entry: SessionEntry, scanNext: Bool) {
        session.append(entry)
        scanGuard.saved(entry.key, at: .now)
        typed = ""
        if scanNext {
            toast = "Saved \(entry.name)"
            AccessibilityNotification.Announcement("Saved \(entry.name)").post()
            typing = false
            phase = .scanning
            if case .keyboard = input { fieldFocused = true }
        } else {
            phase = .leaving
        }
    }

    /// Discard this scan and look again.
    private func scanAgain() {
        if case .reviewing(let draft) = phase, let key = draft.key {
            scanGuard.dismissed(key, at: .now)
        }
        phase = .scanning
        if case .keyboard = input { fieldFocused = true }
    }

    private func addAnother() {
        guard case .confirmingRepeat(let sighting) = phase else { return }
        lookUp(sighting.raw, symbology: sighting.symbology, fromCamera: true)
    }

    private func declineRepeat() {
        guard case .confirmingRepeat(let sighting) = phase else { return }
        scanGuard.dismissed(sighting.key, at: .now)
        phase = .scanning
    }

    /// Leaving, by whichever door: Cancel, Save & done, or the X. If anything
    /// went in, say what before going; if nothing did, there is nothing to
    /// report and the screen just closes.
    private func finish() {
        lookupTask?.cancel()
        setTorch(false)
        if session.isEmpty {
            dismiss()
        } else {
            phase = .summary
        }
    }

    private func setTorch(_ on: Bool) {
        torchOn = on && Torch.isAvailable
        Torch.set(torchOn)
    }

    // MARK: - Bindings for the sheet and the alert

    /// The review sheet is shown exactly while the phase says so. Derived
    /// rather than stored separately, so "is the form open?" has one answer.
    private var reviewing: Binding<BarcodeDraft?> {
        Binding(
            get: { if case .reviewing(let draft) = phase { draft } else { nil } },
            // Only reached if something other than the form's own buttons
            // closed it. Treated as "Scan again", the choice that loses
            // nothing that was saved.
            set: { if $0 == nil, case .reviewing = phase { scanAgain() } }
        )
    }

    private var confirmingRepeat: Binding<Bool> {
        Binding(
            get: { if case .confirmingRepeat = phase { true } else { false } },
            set: { _ in }   // the alert's buttons move the phase on themselves
        )
    }

    private var repeatTitle: String {
        if case .confirmingRepeat(let sighting) = phase {
            "\(sighting.name) again — add another?"
        } else {
            ""
        }
    }
}

/// So a draft can drive `.sheet(item:)`. The code as read is enough: the
/// sheet always closes between one draft and the next, so two drafts are
/// never on screen to be confused.
extension BarcodeDraft: Identifiable {
    var id: String { scanned }
}

// MARK: - The camera

/// VisionKit's scanner, wrapped for SwiftUI.
///
/// `DataScannerViewController` does the hard parts — the capture session,
/// finding the code in the frame, the highlight, the "move closer" guidance —
/// but it is UIKit, and SwiftUI talks to UIKit through a representable plus a
/// coordinator: an object that can be the delegate, because a SwiftUI view is
/// a value that is rebuilt constantly and cannot be.
struct BarcodeScanner: UIViewControllerRepresentable {
    var isRunning: Bool
    /// The only part of the picture codes are read from, in this view's own
    /// coordinates — `ScanWindow`'s box. Empty means not laid out yet.
    var regionOfInterest: CGRect
    var onSighting: (String, Barcode.Symbology) -> Void
    var onLeftFrame: (String, Barcode.Symbology) -> Void
    var onUnavailable: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            // The three symbologies on groceries. UPC-A is not listed because
            // iOS reads it as EAN-13 with a leading zero, which
            // Barcode.normalize already expects.
            recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .upce])],
            qualityLevel: .balanced,
            // One at a time. Two boxes in shot should be two decisions, not
            // a guess about which one was meant.
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isPinchToZoomEnabled: true,
            isGuidanceEnabled: true,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        // The closures capture the current view's state, so the coordinator
        // needs the newest copy every time SwiftUI rebuilds this value.
        context.coordinator.parent = self

        // nil, not an empty rectangle, until there is a real box: VisionKit
        // reads nil as "the whole picture", and an empty region as nowhere.
        let region = regionOfInterest.isEmpty ? nil : regionOfInterest
        if scanner.regionOfInterest != region {
            scanner.regionOfInterest = region
        }

        if isRunning, !scanner.isScanning {
            do {
                try scanner.startScanning()
            } catch {
                // Reported on the next turn of the run loop: changing
                // SwiftUI state in the middle of a view update is undefined.
                Task { onUnavailable() }
            }
        } else if !isRunning, scanner.isScanning {
            scanner.stopScanning()
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController,
                                          coordinator: Coordinator) {
        scanner.stopScanning()
        // A torch left on with no camera on screen has no off switch.
        Torch.set(false)
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var parent: BarcodeScanner

        init(parent: BarcodeScanner) {
            self.parent = parent
        }

        // didAdd fires once per item as it comes into view, not once per
        // frame — which is what lets ScanGuard reason about "still in shot".
        func dataScanner(_ dataScanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in addedItems {
                guard let payload = barcode.payloadStringValue else { continue }
                parent.onSighting(payload, Self.symbology(of: barcode))
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         didRemove removedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in removedItems {
                guard let payload = barcode.payloadStringValue else { continue }
                parent.onLeftFrame(payload, Self.symbology(of: barcode))
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            parent.onUnavailable()
        }

        /// Vision's name for the pattern of bars, in PantryCore's terms. It
        /// matters for eight-digit codes, where EAN-8 and UPC-E are different
        /// numbers that look alike (see `Barcode.Symbology`).
        static func symbology(of barcode: RecognizedItem.Barcode) -> Barcode.Symbology {
            switch barcode.observation.symbology {
            case .ean13: .ean13
            case .ean8:  .ean8
            case .upce:  .upce
            default:     .unknown
            }
        }
    }
}

/// The flashlight, for a cupboard with the light behind you.
///
/// VisionKit's scanner has no torch control, so the light is switched on a
/// camera device directly — and WHICH device turns out to matter. A phone
/// with more than one back lens describes the same hardware several ways: the
/// single wide camera, and a combined camera that hands between lenses for
/// close-ups. The scanner runs on the combined one. Lighting the torch
/// through the single wide camera claims that camera for a second client, and
/// iOS interrupts the scanner's session to allow it — reason
/// `videoDeviceInUseByAnotherClient`. The picture froze until the light went
/// off. Found on an iPhone 15 Plus with the session's interruption
/// notifications logged: the wide camera interrupted the scanner every time,
/// the combined camera never did, and codes kept scanning with the light on.
///
/// Every path that stops the camera turns it off too: a torch left burning
/// after the screen closed is a flat battery somebody does not understand.
enum Torch {
    /// Asked once. The hardware does not grow a torch mid-session, and this
    /// is read every time the top bar is drawn.
    static let isAvailable: Bool = scannerCamera()?.hasTorch ?? false

    /// The camera the light was switched on through, so it is switched off
    /// through the same one. Two device objects can share one physical
    /// light, and asking the other to turn it off can find it already
    /// reporting "off" and do nothing.
    private static var lit: AVCaptureDevice?

    static func set(_ on: Bool) {
        guard let device = on ? scannerCamera() : (lit ?? scannerCamera()),
              device.hasTorch else { return }
        let mode: AVCaptureDevice.TorchMode = on ? .on : .off
        guard device.torchMode != mode, device.isTorchModeSupported(mode) else {
            if !on { lit = nil }
            return
        }
        do {
            try device.lockForConfiguration()
        } catch {
            return
        }
        device.torchMode = mode
        device.unlockForConfiguration()
        lit = on ? device : nil
    }

    /// The back camera VisionKit runs on: the combined camera that switches
    /// lenses for close-ups, where the phone has one, and the single wide
    /// camera on a phone that has nothing else. Most-capable first, because
    /// a phone with three lenses also has a two-lens combination, and the
    /// scanner takes the fullest one.
    static func scannerCamera() -> AVCaptureDevice? {
        let preferred: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera,
        ]
        for type in preferred {
            if let device = AVCaptureDevice.default(type, for: .video, position: .back) {
                return device
            }
        }
        return nil
    }
}

/// The dimmed screen with a clear box cut out of it: where to aim.
private struct ScanWindowOverlay: View {
    let screen: CGSize
    let window: CGRect
    var showsHint: Bool

    var body: some View {
        if !window.isEmpty {
            ZStack {
                // Even-odd fill: the screen-sized rectangle and the box
                // overlap only inside the box, and even-odd leaves overlaps
                // unfilled — so one shape draws the dimming with a hole in it.
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: screen))
                    path.addRoundedRect(
                        in: window,
                        cornerSize: CGSize(width: ScanWindow.cornerRadius, height: ScanWindow.cornerRadius)
                    )
                }
                .fill(.black.opacity(0.5), style: FillStyle(eoFill: true))

                RoundedRectangle(cornerRadius: ScanWindow.cornerRadius)
                    .stroke(.white, lineWidth: 3)
                    .frame(width: window.width, height: window.height)
                    .position(x: window.midX, y: window.midY)

                if showsHint {
                    Text("Fit the barcode in the box")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .shadow(radius: 2)
                        .position(x: window.midX, y: window.maxY + 28)
                }
            }
            // Drawing only. Touches go through to the camera underneath,
            // where pinch-to-zoom lives.
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Permission screens

/// Shown once, before iOS's own camera prompt.
private struct CameraExplainer: View {
    let onContinue: () -> Void
    let onNotNow: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "barcode.viewfinder")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Scan with the camera")
                .font(.title2.weight(.semibold))
            Text("Pantry reads the barcode on food you're adding. Only the "
                 + "barcode number leaves the phone, to look the product up "
                 + "on Open Food Facts.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text("iOS will ask next, and only asks once.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                onContinue()
            } label: {
                Text("Continue").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button("Not now", action: onNotNow)
        }
        .padding(24)
        .padding(.top, 32)
    }
}

/// Camera access is off. Says how to turn it on, and offers the way round.
private struct CameraDenied: View {
    let onOpenSettings: () -> Void
    let onType: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "video.slash")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text("Camera access is off")
                .font(.title2.weight(.semibold))
            Text("Turn on Camera for Pantry in Settings to scan, or type the "
                 + "digits printed under the bars.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                onOpenSettings()
            } label: {
                Text("Open Settings").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            Button("Type the number instead", action: onType)
                .accessibilityIdentifier("type-number")
        }
        .padding(24)
        .padding(.top, 32)
    }
}

// MARK: - The receipt

/// What went in during this session.
///
/// Shown rather than skipped because a run of quick saves is exactly when
/// one goes wrong unnoticed — the wrong size, the same box twice. Every row
/// is already saved; this is for catching a mistake, not for confirming.
private struct SessionSummary: View {
    let entries: [SessionEntry]
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(entries) { entry in
                        LabeledContent(entry.name, value: entry.amount ?? "unknown")
                    }
                } footer: {
                    Text("Everything here is already in your pantry. To change "
                         + "an amount, recount it from the Pantry tab.")
                }
            }
            .accessibilityIdentifier("session-summary")
            .navigationTitle("Saved this session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                        .accessibilityIdentifier("summary-done")
                }
            }
        }
    }
}
