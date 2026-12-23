import Foundation
#if !TEST_WEARABLES
import Combine
import CoreMedia
import CoreVideo
import UIKit
import MWDATCore
import MWDATCamera
import MWDATDisplay
#endif

/// A single DAT device session owns the camera, Display, or both. In tripod
/// mode the iPhone is the only video source. Bluetooth audio is independent.
@MainActor
final class RayBanManager: ObservableObject, FrameSource {
    @Published private(set) var latestFrame: Data?
    @Published private(set) var latestImage: UIImage?
    @Published private(set) var isRunning = false
    @Published private(set) var connectionStatus: FrameSourceStatus = .disconnected
    @Published private(set) var glassesName = "Meta Ray-Ban"
    @Published private(set) var hasActiveDevice = false
    @Published private(set) var isRegistered = false
    @Published private(set) var hasCameraPermission = false
    @Published private(set) var displayStatus = "Off"
    let sourceType: FrameSourceType = .rayBan
    var onLiveFrame: ((CVPixelBuffer) -> Void)?
    private var wantsDisplay = false
    private var displayOnly = false

    private var selector: AutoDeviceSelector?
    private var session: DeviceSession?
    private var retiringSession: DeviceSession?
    private var camera: MWDATCamera.Camera?
    private var display: MWDATDisplay.Display?
    private var displayListener: (any AnyListenerToken)?
    private var listeners: [any AnyListenerToken] = []
    private var registrationTask: Task<Void, Never>?
    private var sessionTask: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var pendingCue: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var visibleCue: UUID?
    private var frameInterval = 1.0
    private var jpegQuality: CGFloat = 0.85
    private var lastCapture = Date.distantPast
    private var lastPreview = Date.distantPast
    private var generation = UUID()

    func configure(frameInterval: TimeInterval, jpegQuality: CGFloat) {
        self.frameInterval = frameInterval
        self.jpegQuality = jpegQuality
    }

    func startMonitoringRegistration() {
        guard ClaudeVisionApp.wearablesAvailable else {
            connectionStatus = .error("Check the Meta app configuration.")
            return
        }
        let wearables = Wearables.shared
        isRegistered = wearables.registrationState == .registered
        registrationTask?.cancel()
        registrationTask = Task { [weak self] in
            let changes = wearables.registrationStateStream()
            if self?.isRegistered == true {
                self?.hasCameraPermission = (try? await wearables.checkPermissionStatus(.camera)) == .granted
            }
            for await state in changes {
                guard let self, !Task.isCancelled else { return }
                self.isRegistered = state == .registered
                if self.isRegistered {
                    self.hasCameraPermission = (try? await wearables.checkPermissionStatus(.camera)) == .granted
                } else {
                    self.hasCameraPermission = false
                    self.stop()
                }
            }
        }
    }

    func register() async {
        guard ClaudeVisionApp.wearablesAvailable, !isRegistered else { return }
        do { try await Wearables.shared.startRegistration() }
        catch { connectionStatus = .error("Registration: \(error.localizedDescription)") }
    }

    // This may switch to Meta AI. Only do it from an explicit Settings action,
    // never unexpectedly from inside a live call.
    func requestCameraPermission() async {
        guard isRegistered else { return }
        do {
            hasCameraPermission = try await Wearables.shared.requestPermission(.camera) == .granted
            if !hasCameraPermission { connectionStatus = .error("Allow the camera in Meta AI.") }
            else if case .error = connectionStatus { connectionStatus = .disconnected }
        } catch { connectionStatus = .error(error.localizedDescription) }
    }

    func start() throws {
        try startSession(displayOnly: false)
    }

    // No glasses camera capability, camera approval or Wi-Fi stream. Failure
    // here must not tear down or change the independent iPhone camera.
    func startDisplayOnly() {
        guard sessionTask == nil else { return }
        guard isRegistered else {
            displayStatus = "Register glasses"
            return
        }
        wantsDisplay = true
        do { try startSession(displayOnly: true) }
        catch { displayStatus = "Unavailable" }
    }

    private func startSession(displayOnly: Bool) throws {
        guard sessionTask == nil else { return }
        guard isRegistered else { throw LiveIssue("Connect glasses in Settings first.") }
        self.displayOnly = displayOnly
        if displayOnly { displayStatus = "Connecting" }
        else { connectionStatus = .connecting }
        let id = generation
        let wearables = Wearables.shared
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            self?.fail("No video. Check Bluetooth, Local Network and the glasses Wi-Fi prompt.", id)
        }
        sessionTask = Task { [weak self] in
            do {
                // DAT only permits one session. A fast stop/share can race
                // the asynchronous teardown of the previous device session.
                if let old = self?.retiringSession {
                    for _ in 0..<50 {
                        if old.state == .stopped { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    guard !Task.isCancelled, self?.generation == id else { return }
                    guard old.state == .stopped else {
                        throw LiveIssue("Glasses are still disconnecting. Try sharing again shortly.")
                    }
                    self?.retiringSession = nil
                }
                let selector: AutoDeviceSelector
                if displayOnly {
                    selector = AutoDeviceSelector(wearables: wearables, filter: { $0.supportsDisplay() })
                } else {
                    let permission = try await wearables.checkPermissionStatus(.camera)
                    guard !Task.isCancelled, self?.generation == id else { return }
                    self?.hasCameraPermission = permission == .granted
                    guard permission == .granted else {
                        throw LiveIssue("Allow the glasses camera in Settings before sharing.")
                    }
                    selector = AutoDeviceSelector(wearables: wearables)
                }
                self?.selector = selector
                if selector.activeDevice == nil {
                    for await device in selector.activeDeviceStream() {
                        guard !Task.isCancelled, self?.generation == id else { return }
                        if device != nil { break }
                    }
                }
                guard !Task.isCancelled, self?.generation == id else { return }
                let session = try wearables.createSession(deviceSelector: selector)
                self?.session = session
                let states = session.stateStream()
                let errors = session.errorPublisher.listen { [weak self] error in
                    guard error != .dwaOutOfStuRange else { return } // DAT 1.2: nonblocking warning
                    Task { @MainActor in self?.fail(error.localizedDescription, id) }
                }
                self?.listeners.append(errors)
                try session.start()
                for await state in states {
                    guard !Task.isCancelled, self?.generation == id else { return }
                    switch state {
                    case .started:
                        self?.hasActiveDevice = true
                        self?.glassesName = session.device?.name ?? "Meta Ray-Ban"
                        if !displayOnly && self?.camera == nil { try self?.attachCamera(to: session, id: id) }
                        self?.attachDisplayIfNeeded()
                    case .paused, .stopping:
                        if !displayOnly { self?.connectionStatus = .connecting }
                    case .stopped: throw LiveIssue("Glasses disconnected. Check Bluetooth and open both hinges.")
                    default: break
                    }
                }
                if !Task.isCancelled { self?.fail("Glasses session ended.", id) }
            } catch { self?.fail(error.localizedDescription, id) }
        }
    }

    private func attachCamera(to session: DeviceSession, id: UUID) throws {
        let config = StreamConfiguration(videoCodec: .raw, resolution: .high, frameRate: 15)
        guard let camera = try session.addCamera(config: config) else {
            throw LiveIssue("Camera unavailable on these glasses.")
        }
        self.camera = camera
        let stream = camera.stream
        listeners.append(stream.statePublisher.listen { [weak self] state in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                switch state {
                case .streaming: self.connectionStatus = self.isRunning ? .connected : .connecting
                case .paused, .waitingForDevice, .starting, .stopping: self.connectionStatus = .connecting
                case .stopped:
                    if self.isRunning { self.fail("Glasses stopped streaming.", id) }
                }
            }
        })
        listeners.append(stream.errorPublisher.listen { [weak self] error in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                if error == .permissionDenied { self.hasCameraPermission = false }
                self.fail(error.localizedDescription, id)
            }
        })
        listeners.append(stream.videoFramePublisher.listen { [weak self] frame in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.receive(frame)
            }
        })
        stream.start()
    }

    func setDisplayEnabled(_ enabled: Bool) {
        wantsDisplay = enabled
        if enabled {
            attachDisplayIfNeeded()
            return
        }
        if displayOnly { stop() } else { stopDisplay() }
    }

    private func stopDisplay() {
        wantsDisplay = false
        pendingCue?.cancel()
        pendingCue = nil
        expiry?.cancel()
        expiry = nil
        visibleCue = nil
        if let listener = displayListener { Task { await listener.cancel() } }
        displayListener = nil
        // Stopping the capability removes its card and tap handlers without
        // stopping the camera. clearDisplay() is for dismissing a single cue.
        display?.stop()
        display = nil
        displayStatus = "Off"
    }

    private func attachDisplayIfNeeded() {
        guard wantsDisplay, display == nil, displayOnly || camera != nil,
              let session, session.state == .started else { return }
        guard session.device?.supportsDisplay() == true else {
            displayStatus = "No display on these glasses"
            return
        }
        do {
            let display = try session.addDisplay()
            self.display = display
            displayStatus = "Connecting"
            displayListener = display.statePublisher.listen { [weak self, weak display] state in
                Task { @MainActor in
                    guard let self, let display, self.wantsDisplay, self.display === display else { return }
                    if state == .started {
                        if self.displayOnly { self.timeout?.cancel() }
                        self.displayStatus = "Ready"
                    }
                    if state == .stopped { self.displayStatus = "Unavailable" }
                }
            }
            display.start()
        } catch { displayStatus = "Unavailable" }
    }

    private func receive(_ frame: MWDATCamera.VideoFrame) {
        guard session?.state == .started, camera?.stream.state == .streaming,
              let pixels = CMSampleBufferGetImageBuffer(frame.sampleBuffer) else { return }
        if !isRunning || !connectionStatus.isConnected {
            timeout?.cancel()
            isRunning = true
            connectionStatus = .connected
        }
        onLiveFrame?(pixels)
        let now = Date()
        guard now.timeIntervalSince(lastPreview) >= 1.0 / 12, let image = frame.makeUIImage() else { return }
        latestImage = image
        lastPreview = now
        if onLiveFrame == nil && now.timeIntervalSince(lastCapture) >= frameInterval {
            lastCapture = now
            latestFrame = image.jpegData(compressionQuality: jpegQuality)
        }
    }

    func showCue(_ text: String?) {
        // Speech can keep streaming for minutes. Only cancel a pending
        // candidate. A displayed card retains its own Dismiss and expiry.
        pendingCue?.cancel()
        guard wantsDisplay, let display, display.state == .started else { return }
        guard let cue = text.flatMap(LiveEvents.cue) else { return }
        pendingCue = Task { [weak self] in
            let id = UUID()
            do {
                try await Task.sleep(for: .milliseconds(950))
                guard let self, !Task.isCancelled, self.wantsDisplay,
                      self.display === display, display.state == .started else { return }
                self.pendingCue = nil
                let card = FlexBox(direction: .column, spacing: 12) {
                    MWDATDisplay.Text("VisionClaude", style: .meta, color: .secondary)
                    MWDATDisplay.Text(cue, style: .body)
                    MWDATDisplay.Button(label: "Dismiss") { [weak self] in
                        Task { @MainActor in await self?.dismiss(id) }
                    }
                }.padding(20).background(.card)
                try await display.send(card)
                guard self.display === display, self.wantsDisplay else { return }
                self.displayStatus = "Ready"
                self.visibleCue = id
                self.expiry?.cancel()
                self.expiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    await self?.dismiss(id)
                }
            } catch is CancellationError {
                return
            } catch {
                if self?.display === display { self?.displayStatus = "Cue failed" }
            }
        }
    }

    private func dismiss(_ id: UUID) async {
        guard visibleCue == id else { return }
        visibleCue = nil
        try? await display?.clearDisplay()
    }

    private func fail(_ message: String, _ id: UUID) {
        guard generation == id else { return }
        let outputOnly = displayOnly
        stop()
        if outputOnly { displayStatus = "Unavailable" }
        else { connectionStatus = .error(message) }
    }

    func stop() {
        generation = UUID()
        stopDisplay()
        displayOnly = false
        timeout?.cancel()
        sessionTask?.cancel()
        sessionTask = nil
        let old = listeners
        listeners.removeAll()
        Task { for listener in old { await listener.cancel() } }
        camera?.stop()
        camera = nil
        if let session, session.state != .stopped {
            retiringSession = session
            if session.state != .stopping { session.stop() }
        }
        session = nil
        selector = nil
        onLiveFrame = nil
        isRunning = false
        connectionStatus = .disconnected
        latestFrame = nil
        latestImage = nil
        lastCapture = .distantPast
        lastPreview = .distantPast
        hasActiveDevice = false
    }

    func consumeFrame() -> Data? { latestFrame }
}
