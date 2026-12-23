import AVFoundation
import CoreVideo
import Foundation
import WebRTC

/// One foreground call. SDP goes to the private broker exactly once. Audio,
/// video and transcript events then travel between this phone and the provider.
@MainActor
final class LiveCall: NSObject {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()

    let model: LiveModel
    var onEvent: ((LiveEvent) -> Void)?
    private var events: LiveEvents
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var microphone: RTCAudioTrack?
    private var video: RTCVideoTrack?
    private var sender: RTCRtpSender?
    private var source: RTCVideoSource?
    private var capturer: RTCVideoCapturer?
    private var lastFrame: UInt64 = 0
    private var sharing: Bool?
    private var ready = false
    private var ending = false
    private var watchdog: Task<Void, Never>?
    private var reconnectTimer: Task<Void, Never>?
    private(set) var supportsVideo = false

    init(model: LiveModel) {
        self.model = model
        events = LiveEvents(model)
    }

    func start(broker: LiveBroker, mode: String) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw LiveIssue("Allow microphone access in iPhone Settings to start a live call.")
        }
        try Task.checkCancellation()
        try AudioSessionManager.shared.configureForVoiceChat()
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let factory = Self.factory
        guard let pc = factory.peerConnection(with: config, constraints: constraints, delegate: self) else {
            throw LiveIssue("WebRTC could not open a connection.")
        }
        peer = pc
        let mic = factory.audioTrack(withTrackId: "microphone")
        mic.isEnabled = false
        microphone = mic
        guard pc.add(mic, streamIds: ["vision"]) != nil else { throw LiveIssue("No microphone track.") }

        // Negotiate send-only video without opening either camera. Attach
        // the track only when the user explicitly starts sharing.
        let videoSource = factory.videoSource()
        videoSource.adaptOutputFormat(toWidth: 720, height: 1280, fps: 6)
        source = videoSource
        capturer = RTCVideoCapturer(delegate: videoSource)
        let track = factory.videoTrack(with: videoSource, trackId: "view")
        track.isEnabled = false
        video = track
        let options = RTCRtpTransceiverInit()
        options.direction = .sendOnly
        options.streamIds = ["vision"]
        guard let transceiver = pc.addTransceiver(with: track, init: options),
              let data = pc.dataChannel(forLabel: model.channel, configuration: RTCDataChannelConfiguration()) else {
            throw LiveIssue("Cannot create the live media tracks.")
        }
        sender = transceiver.sender
        channel = data
        data.delegate = self
        deadline(seconds: 40, message: "No live session acknowledgement. Check the network and broker.")
        let offer = try await pc.offer(for: constraints)
        try Task.checkCancellation()
        try await pc.setLocalDescription(offer)
        // Neither endpoint accepts trickle ICE on this signaling route.
        for _ in 0..<60 {
            if pc.iceGatheringState == .complete { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        guard let sdp = pc.localDescription?.sdp, sdp.contains("m=video"),
              model != .openAI || sdp.localizedCaseInsensitiveContains("H264/90000") else {
            throw LiveIssue("WebRTC did not offer a compatible video codec.")
        }
        let answer = try await broker.answer(model: model, sdp: sdp, mode: mode)
        try Task.checkCancellation()
        supportsVideo = LiveSDP.acceptsVideo(answer)
        try await pc.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
    }

    func setMicrophone(_ enabled: Bool) {
        microphone?.isEnabled = enabled && ready && !ending
    }

    func setVideo(_ enabled: Bool) {
        let share = enabled && supportsVideo && ready && !ending
        guard sharing != share else { return }
        sharing = share
        video?.isEnabled = share
        sender?.track = share ? video : nil
        lastFrame = 0
        if ready && !ending && model == .openAI {
            let instruction = share
                ? "Camera sharing has started. Use only new frames. Don't announce the change."
                : "Camera off. Earlier frames are history. Say you have no current view if asked. Don't announce the change."
            send(["type": "session.instructions.append", "event_id": UUID().uuidString,
                  "delegation_id": NSNull(), "content": instruction])
        }
    }

    func push(_ pixels: CVPixelBuffer) {
        guard ready, !ending, video?.isEnabled == true, let source, let capturer else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now - lastFrame >= 160_000_000 else { return }
        lastFrame = now
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: pixels),
                                  rotation: ._0, timeStampNs: Int64(now))
        source.capturer(capturer, didCapture: frame)
    }

    /// Stop sending immediately, but allow a short window for final usage.
    /// On interruption/background/cancellation close the transport immediately.
    func end(immediately: Bool) {
        ending = true
        setMicrophone(false)
        setVideo(false)
        reconnectTimer?.cancel()
        if !immediately && ready && send(model.closeEvent) {
            deadline(seconds: 2, message: nil)
        } else {
            finish()
        }
    }

    @discardableResult
    private func send(_ payload: [String: Any]) -> Bool {
        guard let channel, channel.readyState == .open,
              let data = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        return channel.sendData(RTCDataBuffer(data: data, isBinary: false))
    }

    private func deadline(seconds: Int, message: String?) {
        watchdog?.cancel()
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.finish(message)
        }
    }

    private func finish(_ message: String? = nil) {
        watchdog?.cancel()
        reconnectTimer?.cancel()
        let callback = onEvent
        onEvent = nil
        ready = false
        ending = true
        channel?.delegate = nil
        channel?.close()
        peer?.delegate = nil
        peer?.close()
        peer = nil
        channel = nil
        microphone = nil
        sender = nil
        video = nil
        source = nil
        capturer = nil
        callback?(message.map(LiveEvent.failure) ?? .ended)
    }

    private func receive(_ data: Data) {
        guard peer != nil, let event = events.receive(data) else { return }
        switch event {
        case .ready:
            guard !ending, !ready else { return }
            watchdog?.cancel()
            ready = true
            setMicrophone(true)
            setVideo(false)
            AudioSessionManager.shared.routeToBluetoothMicIfAvailable()
            onEvent?(.ready)
        case .caption(let row):
            guard ready, !ending else { return }
            onEvent?(event)
            // OpenAI supplies timed deltas, not turn boundaries. Debounce
            // only a complete, still-eligible candidate, never a row suffix.
            if model == .openAI && row.role == .assistant { onEvent?(.displayCue(events.openAICue)) }
        case .displayCue:
            if ready && !ending { onEvent?(event) }
        case .ended: finish()
        case .failure(let reason): finish(reason)
        }
    }

    private func iceChanged(_ state: RTCIceConnectionState) {
        guard !ending else { return }
        switch state {
        case .connected, .completed: reconnectTimer?.cancel()
        case .closed, .failed: finish("Media connection lost. Start a new call.")
        case .disconnected:
            // Glasses may briefly move the phone onto their Wi-Fi network.
            reconnectTimer?.cancel()
            reconnectTimer = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                self?.finish("Media connection lost. Check cellular data when using glasses.")
            }
        default: break
        }
    }
}

extension LiveCall: RTCDataChannelDelegate, RTCPeerConnectionDelegate {
    nonisolated func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let data = buffer.data
        DispatchQueue.main.async { [weak self] in self?.receive(data) }
    }

    nonisolated func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        guard dataChannel.readyState == .closed else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.finish(self.ending ? nil : "The provider closed the connection.")
        }
    }

    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        DispatchQueue.main.async { [weak self] in self?.iceChanged(newState) }
    }
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ pc: RTCPeerConnection) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ pc: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}
