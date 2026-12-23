import Foundation
import Combine
import CoreVideo
import UIKit
import AVFoundation

enum SessionState: String {
    case disconnected = "Disconnected"
    case idle = "Ready"
    case listening = "Listening"
    case thinking = "Thinking"
    case speaking = "Speaking"
}

@MainActor
class SessionViewModel: ObservableObject {
    @Published var state: SessionState = .disconnected
    @Published var transcript: [TranscriptMessage] = []
    @Published var currentTranscription: String = ""
    @Published var isConnected: Bool = false
    @Published var errorMessage: String?
    @Published var isProcessing: Bool = false
    @Published var connectionMode: ClaudeBridge.ConnectionMode = .channel
    @Published private(set) var livePhase = LivePhase.idle
    @Published private(set) var micEnabled = false
    @Published private(set) var sharingCamera = false
    @Published private(set) var videoAvailable = false
    @Published private(set) var displayStatus = "Off"
    private var liveCall: LiveCall?
    private var connectTask: Task<Void, Never>?
    private var cameraTask: Task<Void, Never>?
    var usesLive: Bool { config.liveModel != nil }

    @Published var config: ClaudeConfig {
        didSet {
            if config.liveModel != oldValue.liveModel {
                disconnect()
                transcript.removeAll()
                errorMessage = nil
            } else if !usesLive && (config.gatewayHost != oldValue.gatewayHost ||
                                     config.gatewayPort != oldValue.gatewayPort ||
                                     config.channelToken != oldValue.channelToken) {
                // Don't let an old connection retry with half-edited settings.
                disconnect()
            }
            if config.displayCues != oldValue.displayCues {
                if activeFrameSource == .iPhone && cameraManager.isRunning && config.displayCues == true {
                    rayBanManager.startDisplayOnly()
                } else {
                    rayBanManager.setDisplayEnabled(config.displayCues == true)
                }
            }
            bridge.updateConfig(config)
            speechManager.configureElevenLabs(
                apiKey: config.elevenLabsAPIKey,
                voiceId: config.elevenLabsVoiceId
            )
            speechManager.setVoice(config.elevenLabsVoiceId)
            speechManager.setPauseThreshold(config.speechPauseThreshold)
            config.save()
        }
    }

    // Frame sources
    @Published var activeFrameSource: FrameSourceType = .iPhone {
        didSet {
            guard activeFrameSource != oldValue else { return }
            config.useGlasses = activeFrameSource == .rayBan
            switchFrameSource()
        }
    }
    @Published var frameSourceStatus: FrameSourceStatus = .disconnected
    @Published var rayBanFrame: UIImage?

    // Mode system
    @Published var modeManager = ModeManager()

    // QR/Barcode toast
    @Published var codeToastMessage: String?
    @Published var codeToastDetectedCode: DetectedCode?

    let bridge: ClaudeBridge
    let speechManager = SpeechManager()
    let cameraManager = CameraManager()
    let rayBanManager = RayBanManager()
    private var cancellables = Set<AnyCancellable>()

    init(config: ClaudeConfig = ClaudeConfig.load()) {
        self.config = config
        self.bridge = ClaudeBridge(config: config)
        self.activeFrameSource = config.useGlasses == true ? .rayBan : .iPhone
        setupBindings()
        setupBridgeCallbacks()
        setupCodeDetection()
        rayBanManager.startMonitoringRegistration()
        speechManager.configureElevenLabs(
            apiKey: config.elevenLabsAPIKey,
            voiceId: config.elevenLabsVoiceId
        )

        // Forward Ray-Ban frames for SwiftUI reactivity
        rayBanManager.$latestImage
            .receive(on: RunLoop.main)
            .assign(to: &$rayBanFrame)

        modeManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        rayBanManager.$displayStatus.assign(to: &$displayStatus)
        rayBanManager.$connectionStatus
            .sink { [weak self] in self?.cameraStatus($0, source: .rayBan) }
            .store(in: &cancellables)
        cameraManager.$connectionStatus
            .sink { [weak self] in self?.cameraStatus($0, source: .iPhone) }
            .store(in: &cancellables)

        // Forward bridge connection state
        bridge.$isConnected
            .receive(on: RunLoop.main)
            .sink { [weak self] connected in
                guard let self, !self.usesLive else { return }
                self.isConnected = connected
                if !connected { self.state = .disconnected }
            }
            .store(in: &cancellables)

        bridge.$mode
            .receive(on: RunLoop.main)
            .assign(to: &$connectionMode)
    }

    // MARK: - Bridge Callbacks

    private func setupBridgeCallbacks() {
        // When Claude replies via the channel
        bridge.onReply = { [weak self] text, audioUrl in
            Task { @MainActor [weak self] in
                guard let self, !self.usesLive, self.bridge.isConnected else { return }

                self.transcript.append(TranscriptMessage(role: .assistant, text: text))
                self.rayBanManager.showCue(text)
                self.isProcessing = false

                if let audioUrl, let url = URL(string: audioUrl) {
                    // Play TTS audio from channel server
                    self.state = .speaking
                    self.speechManager.playRemoteAudio(url: url) { [weak self] in
                        Task { @MainActor in
                            guard let self, self.isConnected, self.state == .speaking else { return }
                            self.startListening()
                        }
                    }
                } else {
                    // Fallback to local TTS
                    self.state = .speaking
                    self.speechManager.speak(text)
                    self.observeSpeechCompletion()
                }
            }
        }

        bridge.onStatus = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self, !self.usesLive, self.bridge.isConnected else { return }
                if status == "connected" {
                    self.state = .idle
                    self.errorMessage = nil
                    try? AudioSessionManager.shared.configureForVoiceChat()
                    self.startActiveFrameSource()
                }
            }
        }

        bridge.onDisconnect = { [weak self] in
            Task { @MainActor in
                guard self?.usesLive == false else { return }
                self?.state = .disconnected
            }
        }
    }

    // MARK: - QR/Barcode Detection

    private func setupCodeDetection() {
        cameraManager.$lastDetectedCode
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] code in
                guard let self else { return }
                self.handleDetectedCode(code)
            }
            .store(in: &cancellables)
    }

    private func handleDetectedCode(_ code: DetectedCode) {
        guard !usesLive, isConnected else { return }
        if modeManager.activeMode.id == "qr_scanner" {
            // In QR Scanner mode: automatically send to Claude
            let message = "I scanned a \(code.type) code: \(code.value). What is this?"
            Task { await self.sendText(message) }
        } else {
            // In other modes: show a toast notification
            codeToastDetectedCode = code
            codeToastMessage = "\(code.type): \(code.value)"
            // Auto-dismiss toast after 5 seconds
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                if self?.codeToastDetectedCode?.timestamp == code.timestamp {
                    self?.codeToastMessage = nil
                    self?.codeToastDetectedCode = nil
                }
            }
        }
    }

    func sendCodeToChat(_ code: DetectedCode) {
        codeToastMessage = nil
        codeToastDetectedCode = nil
        let message = "I scanned a \(code.type) code: \(code.value). What is this?"
        Task { await self.sendText(message) }
    }

    func copyCodeToClipboard(_ code: DetectedCode) {
        UIPasteboard.general.string = code.value
        codeToastMessage = "Copied!"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.codeToastMessage = nil
            self?.codeToastDetectedCode = nil
        }
    }

    // MARK: - Connection

    func connect() async {
        guard !usesLive else { return }
        errorMessage = nil
        guard !config.channelToken.isEmpty else {
            errorMessage = "Add the Claude channel token in Settings, or choose a live model."
            return
        }
        guard config.wsURL != nil else {
            errorMessage = "Enter the Mac hostname or IPv4 address in Host, and the port separately."
            return
        }

        _ = await speechManager.requestAuthorization()
        guard !usesLive, !Task.isCancelled, config.wsURL != nil, !config.channelToken.isEmpty else { return }
        // The original Claude Code channel is separate from paid live calls.
        bridge.mode = .channel
        bridge.connectWebSocket()

        // Also check health endpoint for status
        do {
            let health = try await bridge.checkHealth()
            if health.status == "ok" {
                print("[Session] Channel server health OK")
            }
        } catch {
            print("[Session] Health check failed (channel may still connect via WS): \(error.localizedDescription)")
        }
    }

    func disconnect() {
        endLive(immediately: true)
        if speechManager.isListening { speechManager.stopListening() }
        speechManager.stopSpeaking()
        cameraManager.stop()
        rayBanManager.stop()
        bridge.disconnect()
        isConnected = false
        isProcessing = false
        currentTranscription = ""
        codeToastMessage = nil
        codeToastDetectedCode = nil
        frameSourceStatus = .disconnected
        state = .disconnected
    }

    func connectGlasses() async {
        await rayBanManager.register()
    }

    // MARK: - Native live calls (never started by app launch, a reconnect or a mode change)

    func startLive() {
        guard let model = config.liveModel, livePhase == .idle else { return }
        let broker: LiveBroker
        do {
            broker = try LiveBroker(origin: BrokerOrigin(config.liveBroker))
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        disconnect()
        transcript.removeAll()
        errorMessage = nil
        livePhase = .connecting
        let call = LiveCall(model: model)
        liveCall = call
        let mode = modeManager.activeMode.systemPrompt
        call.onEvent = { [weak self, weak call] event in
            guard let self, let call, self.liveCall === call else { return }
            switch event {
            case .ready:
                self.livePhase = .active
                self.isConnected = true
                self.micEnabled = true
                self.state = .listening
                self.videoAvailable = call.supportsVideo
                if !call.supportsVideo { self.errorMessage = "The provider accepted audio only." }
            case .caption(let row):
                if let index = self.transcript.lastIndex(where: { $0.id == row.id }) {
                    self.transcript[index].text = row.text
                } else {
                    self.transcript.append(row)
                    if self.transcript.count > 60 { self.transcript.removeFirst() }
                }
            case .displayCue(let cue):
                self.rayBanManager.showCue(cue)
            case .failure(let message): self.finishLive(error: message)
            case .ended: self.finishLive()
            }
        }
        connectTask = Task { [weak self] in
            do {
                try await call.start(broker: broker, mode: mode)
            } catch {
                guard let self, self.liveCall === call, !Task.isCancelled else { return }
                self.errorMessage = error.localizedDescription
                self.endLive(immediately: true)
            }
        }
    }

    func endLive(immediately: Bool = false) {
        guard let liveCall else { return }
        connectTask?.cancel()
        livePhase = .ending
        micEnabled = false
        stopSharing()
        liveCall.end(immediately: immediately)
    }

    private func finishLive(error: String? = nil) {
        connectTask?.cancel()
        connectTask = nil
        liveCall = nil
        stopSharing()
        livePhase = .idle
        state = .disconnected
        isConnected = false
        micEnabled = false
        videoAvailable = false
        if let error { errorMessage = error }
        AudioSessionManager.shared.deactivate()
    }

    func toggleLiveMic() {
        guard livePhase == .active else { return }
        micEnabled.toggle()
        liveCall?.setMicrophone(micEnabled)
        state = micEnabled ? .listening : .idle
    }

    func toggleLiveCamera() {
        guard livePhase == .active, videoAvailable else { return }
        if sharingCamera {
            stopSharing()
            return
        }
        errorMessage = nil
        sharingCamera = true
        frameSourceStatus = .connecting
        cameraTask = Task { [weak self] in
            guard let self else { return }
            if self.activeFrameSource == .iPhone {
                let granted = await AVCaptureDevice.requestAccess(for: .video)
                guard !Task.isCancelled else { return }
                guard granted else {
                    self.stopSharing()
                    self.errorMessage = "Allow camera access in iPhone Settings. Voice is still on."
                    return
                }
            }
            guard !Task.isCancelled, self.sharingCamera, self.livePhase == .active else { return }
            self.startActiveFrameSource()
        }
    }

    private func stopSharing() {
        cameraTask?.cancel()
        cameraTask = nil
        guard sharingCamera else { return }
        sharingCamera = false
        liveCall?.setVideo(false)
        cameraManager.stop()
        rayBanManager.stop()
        frameSourceStatus = .disconnected
    }

    private func cameraStatus(_ status: FrameSourceStatus, source: FrameSourceType) {
        guard activeFrameSource == source else { return }
        frameSourceStatus = status
        if source == .iPhone && config.displayCues == true {
            switch status {
            case .connected: rayBanManager.startDisplayOnly()
            case .error, .disconnected: rayBanManager.stop()
            case .connecting: break
            }
        }
        if case .error(let message) = status {
            errorMessage = message
            // Both managers stop their capture before publishing a failure.
            if sharingCamera {
                sharingCamera = false
                liveCall?.setVideo(false)
            }
        } else if sharingCamera && livePhase == .active {
            liveCall?.setVideo(status.isConnected)
            if case .disconnected = status { sharingCamera = false }
        }
    }

    // MARK: - Frame Source

    private func switchFrameSource() {
        if usesLive {
            stopSharing()
            frameSourceStatus = .disconnected
            return
        }
        cameraManager.stop()
        rayBanManager.stop()
        guard isConnected else { return }

        if activeFrameSource == .rayBan {
            // Reconfigure audio session for Bluetooth, then route mic
            try? AudioSessionManager.shared.configureForVoiceChat()
            // Retry mic routing after DAT SDK has had time to set up streaming
            // The SDK may reset the audio route when it starts
            for delay in [0.5, 1.5, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    AudioSessionManager.shared.routeToBluetoothMicIfAvailable()
                }
            }
            if isConnected && !speechManager.isListening {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.startListening()
                }
            }
        }
        startActiveFrameSource()
    }

    private func startActiveFrameSource() {
        guard !usesLive || (sharingCamera && livePhase == .active) else { return }
        let forward: ((CVPixelBuffer) -> Void)? = liveCall.map { call in
            { [weak call] pixels in call?.push(pixels) }
        }
        do {
            switch activeFrameSource {
            case .iPhone:
                cameraManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
                cameraManager.onLiveFrame = forward
                try cameraManager.start()
            case .rayBan:
                rayBanManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
                rayBanManager.onLiveFrame = forward
                rayBanManager.setDisplayEnabled(config.displayCues == true)
                try rayBanManager.start()
            }
            errorMessage = nil
        } catch {
            if usesLive { stopSharing() }
            frameSourceStatus = .error(error.localizedDescription)
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Interrupt

    func interruptSpeaking() {
        speechManager.stopSpeaking()
        print("[Session] Speaking interrupted by user — resuming listening")
        // Brief delay for audio session to settle after stopping playback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.startListening()
        }
    }

    // MARK: - Voice

    func toggleListening() {
        if speechManager.isListening {
            speechManager.stopListening()
            state = .idle
        } else {
            startListening()
        }
    }

    func startListening() {
        guard !usesLive, isConnected else { return }
        if speechManager.isSpeaking {
            speechManager.stopSpeaking()
        }
        do {
            try speechManager.startListening()
            state = .listening
            errorMessage = nil
        } catch {
            errorMessage = "Mic: \(error.localizedDescription)"
        }
    }

    private func setupBindings() {
        speechManager.$transcribedText
            .receive(on: RunLoop.main)
            .sink { [weak self] text in
                guard self?.usesLive == false else { return }
                self?.currentTranscription = text
            }
            .store(in: &cancellables)

        speechManager.onSpeechPause = { [weak self] text in
            Task { @MainActor in
                await self?.handleUserSpeech(text)
            }
        }

        speechManager.setPauseThreshold(config.speechPauseThreshold)

        NotificationCenter.default.publisher(for: .audioInterruptionBegan)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                if self?.usesLive == true {
                    self?.endLive(immediately: true)
                    return
                }
                self?.speechManager.stopListening()
                self?.speechManager.stopSpeaking()
                self?.state = .idle
            }
            .store(in: &cancellables)
    }

    // MARK: - Send Message

    func sendText(_ text: String) async {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await handleUserSpeech(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func handleUserSpeech(_ text: String) async {
        guard !usesLive, !isProcessing else { return }
        guard isConnected else {
            errorMessage = "Connect to Claude Code first."
            return
        }
        isProcessing = true

        transcript.append(TranscriptMessage(role: .user, text: text))
        currentTranscription = ""
        state = .thinking
        errorMessage = nil

        // Prepend mode system prompt as context
        let modeContext = modeManager.activeMode.systemPrompt
        let fullText = "[Mode: \(modeManager.activeMode.name)] \(modeContext)\n\nUser: \(text)"

        // Grab latest frame
        var image: Data?
        let source: String
        switch activeFrameSource {
        case .iPhone:
            image = cameraManager.consumeFrame()
            source = "iphone"
        case .rayBan:
            image = rayBanManager.consumeFrame()
            source = "rayban"
        }

        if bridge.mode == .channel {
            // Channel mode: send via WebSocket or HTTP upload
            if let imageData = image, imageData.count > 100_000 {
                // Large images: use HTTP multipart (avoids base64 bloat)
                do {
                    try await bridge.uploadImage(text: fullText, image: imageData, source: source)
                } catch {
                    guard !usesLive, isConnected else { return }
                    print("[Session] Upload error, falling back to WS: \(error)")
                    bridge.sendMessage(text: fullText, image: imageData, source: source)
                }
            } else {
                // Small images or text-only: send via WebSocket
                bridge.sendMessage(text: fullText, image: image, source: source)
            }
            // Reply comes back via onReply callback — don't set isProcessing = false here

        } else {
            // Gateway mode: REST fallback
            do {
                let response = try await bridge.chatREST(text: fullText, images: image.map { [$0] } ?? [])
                guard !usesLive else { return }
                transcript.append(TranscriptMessage(
                    role: .assistant,
                    text: response.text,
                    toolCalls: response.tool_calls
                ))
                state = .speaking
                speechManager.speak(response.text)
                observeSpeechCompletion()
            } catch {
                errorMessage = error.localizedDescription
                state = .idle
            }
            isProcessing = false
        }
    }

    private func observeSpeechCompletion() {
        speechManager.$isSpeaking
            .dropFirst()
            .filter { !$0 }
            .first()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isConnected, self.state == .speaking else { return }
                self.startListening()
            }
            .store(in: &cancellables)
    }

    func resetConversation() async {
        transcript.removeAll()
        bridge.resetConversation()
        errorMessage = nil
    }
}
