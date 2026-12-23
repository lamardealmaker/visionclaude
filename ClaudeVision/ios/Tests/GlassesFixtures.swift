#if TEST_WEARABLES
import Foundation

// Minimal test doubles for the glasses manager, not an implementation of DAT.
// Apple, WebRTC and Meta frameworks are only resolved by the native iOS build.

@propertyWrapper struct Published<V> {
    var wrappedValue: V
    init(wrappedValue: V) { self.wrappedValue = wrappedValue }
}
protocol ObservableObject {}
enum ClaudeVisionApp { static let wearablesAvailable = true }
struct UIImage { func jpegData(compressionQuality: CGFloat) -> Data? { Data([1]) } }
typealias CVPixelBuffer = Int
func CMSampleBufferGetImageBuffer(_ sample: Int) -> Int? { sample }

protocol AnyListenerToken: Sendable { func cancel() async }
struct Token: AnyListenerToken { func cancel() async {} }
final class Publisher<T>: @unchecked Sendable {
    var callback: (@Sendable (T) -> Void)?
    func listen(_ handler: @escaping @Sendable (T) -> Void) -> any AnyListenerToken {
        callback = handler
        return Token()
    }
    func emit(_ value: T) { callback?(value) }
}
enum Registration { case registered, available }
enum Permission { case camera }
enum Consent { case granted, denied }
enum DeviceError: Error { case dwaOutOfStuRange, unavailable }
enum DeviceSessionState { case idle, starting, started, paused, stopping, stopped }
enum StreamState { case stopping, stopped, waitingForDevice, starting, streaming, paused }
enum StreamError: Error { case permissionDenied, other }
enum DisplayState { case starting, started, stopping, stopped }
enum VideoCodec { case raw }
enum Resolution { case high }
struct StreamConfiguration {
    let videoCodec: VideoCodec
    let resolution: Resolution
    let frameRate: UInt
}
class Device {
    var name: String? { "Fixture" }
    var hasDisplay = true
    func supportsDisplay() -> Bool { hasDisplay }
}
final class AutoDeviceSelector {
    var activeDevice: String?
    init(wearables: Wearables, filter: (@Sendable (Device) -> Bool)? = nil) {
        activeDevice = (filter?(wearables.device) ?? true) ? "fixture" : nil
    }
    func activeDeviceStream() -> AsyncStream<String?> { AsyncStream { _ in } }
}
enum MWDATCamera {
    struct VideoFrame {
        var sampleBuffer: Int = 42
        func makeUIImage() -> UIImage? { UIImage() }
    }
    final class Camera {
        let stream = Stream()
        func stop() { stream.state = .stopped }
    }
    final class Stream {
        var state: StreamState = .stopped
        let statePublisher = Publisher<StreamState>()
        let errorPublisher = Publisher<StreamError>()
        let videoFramePublisher = Publisher<VideoFrame>()
        func start() {
            state = .streaming
            statePublisher.emit(state)
        }
        func frame() { videoFramePublisher.emit(VideoFrame()) }
    }
}
protocol Component: Sendable {}
@resultBuilder struct CardBuilder {
    static func buildBlock(_ components: any Component...) -> [any Component] { components }
}
enum MWDATDisplay {
    enum Style { case body, meta }
    enum Color { case secondary }
    struct Text: Component {
        let value: String
        init(_ text: String, style: Style, color: Color? = nil) { value = text }
    }
    struct Button: Component {
        let label: String
        let onClick: @Sendable () -> Void
    }
    final class Display: @unchecked Sendable {
        let statePublisher = Publisher<DisplayState>()
        var state: DisplayState = .stopped
        var visible: FlexBox?
        var sends = 0
        var clears = 0
        var stops = 0
        func start() {
            state = .started
            statePublisher.emit(state)
        }
        func stop() {
            stops += 1
            state = .stopped
            visible = nil
            statePublisher.emit(state)
        }
        func send(_ card: FlexBox) async throws {
            precondition(state == .started)
            visible = card
            sends += 1
        }
        func clearDisplay() async throws {
            visible = nil
            clears += 1
        }
    }
}
enum Direction { case column }
enum Background { case card }
struct FlexBox {
    var pieces: [any Component]
    init(direction: Direction, spacing: CGFloat, @CardBuilder content: () -> [any Component]) {
        pieces = content()
    }
    func padding(_ amount: CGFloat) -> Self { self }
    func background(_ bg: Background) -> Self { self }
    var cue: String { (pieces[1] as! MWDATDisplay.Text).value }
    func tap() { (pieces[2] as! MWDATDisplay.Button).onClick() }
}
final class DeviceSession: @unchecked Sendable {
    let device: Device?
    let errorPublisher = Publisher<DeviceError>()
    var state: DeviceSessionState = .idle
    var camera: MWDATCamera.Camera?
    var display: MWDATDisplay.Display?
    var events: AsyncStream<DeviceSessionState>.Continuation?
    var needsManualTeardown = false
    init(device: Device) { self.device = device }
    func stateStream() -> AsyncStream<DeviceSessionState> { AsyncStream { events = $0 } }
    func start() throws {
        state = .started
        events?.yield(state)
    }
    func stop() {
        state = .stopping
        if !needsManualTeardown { completeTeardown() }
    }
    func completeTeardown() {
        state = .stopped
        events?.yield(state)
        events?.finish()
    }
    func addCamera(config: StreamConfiguration) throws -> MWDATCamera.Camera? {
        precondition(state == .started)
        camera = MWDATCamera.Camera()
        return camera
    }
    func addDisplay() throws -> MWDATDisplay.Display {
        precondition(state == .started && device!.supportsDisplay())
        display = MWDATDisplay.Display()
        return display!
    }
}
final class Wearables: @unchecked Sendable {
    static let shared = Wearables()
    var registrationState: Registration = .registered
    var access: Consent = .denied
    let device = Device()
    var checks = 0
    var requests = 0
    var sessions = [DeviceSession]()
    func registrationStateStream() -> AsyncStream<Registration> { AsyncStream { _ in } }
    func checkPermissionStatus(_ key: Permission) async throws -> Consent {
        checks += 1
        return access
    }
    func requestPermission(_ key: Permission) async throws -> Consent {
        requests += 1
        return access
    }
    func startRegistration() async throws {}
    func createSession(deviceSelector: AutoDeviceSelector) throws -> DeviceSession {
        precondition(deviceSelector.activeDevice != nil)
        precondition(sessions.last?.state == .stopped || sessions.isEmpty)
        let session = DeviceSession(device: device)
        sessions.append(session)
        return session
    }
}
#endif
