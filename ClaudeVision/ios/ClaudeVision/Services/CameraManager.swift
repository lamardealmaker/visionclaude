import Foundation
import AVFoundation
import Combine
import CoreVideo
import UIKit

// MARK: - Detected Code Model

struct DetectedCode: Equatable {
    let type: String
    let value: String
    let timestamp: Date

    static func == (lhs: DetectedCode, rhs: DetectedCode) -> Bool {
        lhs.type == rhs.type && lhs.value == rhs.value
    }
}

// MARK: - Camera Manager

class CameraManager: NSObject, ObservableObject, FrameSource {
    @Published var latestFrame: Data?
    @Published var latestImage: UIImage?
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var connectionStatus: FrameSourceStatus = .disconnected
    @Published var frameCount: Int = 0
    @Published var lastDetectedCode: DetectedCode?
    var onLiveFrame: ((CVPixelBuffer) -> Void)?

    let sourceType: FrameSourceType = .iPhone

    let captureSession = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let metadataOutput = AVCaptureMetadataOutput()
    private let processingQueue = DispatchQueue(label: "camera.processing")
    private let sessionQueue = DispatchQueue(label: "camera.session", qos: .userInitiated)
    private let context = CIContext()
    private var generation = UUID()
    private var lastCaptureTime: Date = .distantPast
    private var frameInterval: TimeInterval = 1.0
    private var jpegQuality: CGFloat = 0.5
    private var isConfigured = false

    // QR/Barcode debounce
    private var lastCodeValue: String?
    private var lastCodeTime: Date = .distantPast
    private let codeDebounceInterval: TimeInterval = 3.0

    // Supported barcode types
    private let supportedCodeTypes: [AVMetadataObject.ObjectType] = [
        .qr,
        .ean13,
        .ean8,
        .code128,
        .code39,
        .upce,
        .pdf417,
        .aztec,
        .dataMatrix
    ]

    func configure(frameInterval: TimeInterval = 1.0, jpegQuality: CGFloat = 0.5) {
        self.frameInterval = frameInterval
        self.jpegQuality = jpegQuality
    }

    func start() throws {
        guard !isRunning else { return }
        if case .connecting = connectionStatus { return }

        if !isConfigured {
            captureSession.beginConfiguration()
            captureSession.automaticallyConfiguresApplicationAudioSession = false
            // Use 1080p for sharp preview
            captureSession.sessionPreset = .hd1920x1080

            // Clear any existing inputs/outputs
            for input in captureSession.inputs {
                captureSession.removeInput(input)
            }
            for output in captureSession.outputs {
                captureSession.removeOutput(output)
            }

            guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: camera) else {
                captureSession.commitConfiguration()
                throw CameraError.noCameraAvailable
            }

            // Set 30fps on the camera device
            do {
                try camera.lockForConfiguration()
                camera.activeVideoMinFrameDuration = CMTimeMake(value: 1, timescale: 30)
                camera.activeVideoMaxFrameDuration = CMTimeMake(value: 1, timescale: 30)
                // Enable auto-focus for clarity
                if camera.isFocusModeSupported(.continuousAutoFocus) {
                    camera.focusMode = .continuousAutoFocus
                }
                // Enable auto-exposure
                if camera.isExposureModeSupported(.continuousAutoExposure) {
                    camera.exposureMode = .continuousAutoExposure
                }
                camera.unlockForConfiguration()
            } catch {
                print("[Camera] Could not configure device: \(error)")
            }

            guard captureSession.canAddInput(input) else {
                captureSession.commitConfiguration()
                throw CameraError.noCameraAvailable
            }
            captureSession.addInput(input)

            // Video output for frame capture
            // Callbacks only forward a pixel buffer or enqueue a JPEG. Keep
            // lifecycle and privacy checks serialized with the main UI.
            videoOutput.setSampleBufferDelegate(self, queue: .main)
            videoOutput.alwaysDiscardsLateVideoFrames = true
            // Request high-quality pixel format
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            ]

            guard captureSession.canAddOutput(videoOutput) else {
                captureSession.commitConfiguration()
                throw CameraError.noCameraAvailable
            }
            captureSession.addOutput(videoOutput)
            if let connection = videoOutput.connection(with: .video), connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }

            // Metadata output for QR/barcode detection
            if captureSession.canAddOutput(metadataOutput) {
                captureSession.addOutput(metadataOutput)
                metadataOutput.setMetadataObjectsDelegate(self, queue: .main)
                // Only set types that the output actually supports
                let available = metadataOutput.availableMetadataObjectTypes
                let desired = supportedCodeTypes.filter { available.contains($0) }
                metadataOutput.metadataObjectTypes = desired
                print("[Camera] QR/Barcode detection enabled for: \(desired.map { $0.rawValue })")
            }

            captureSession.commitConfiguration()
            isConfigured = true
        }

        connectionStatus = .connecting
        let id = generation
        sessionQueue.async { [weak self, captureSession] in
            captureSession.startRunning()
            let started = captureSession.isRunning
            DispatchQueue.main.async {
                guard let self, id == self.generation else { return }
                self.isRunning = started
                self.connectionStatus = started ? .connected : .error("Camera could not start.")
            }
        }
    }

    func stop() {
        generation = UUID()
        onLiveFrame = nil
        sessionQueue.async { [captureSession] in
            if captureSession.isRunning { captureSession.stopRunning() }
        }
        latestFrame = nil
        latestImage = nil
        lastCaptureTime = .distantPast
        isRunning = false
        connectionStatus = .disconnected
    }

    func consumeFrame() -> Data? {
        latestFrame
    }
}

// MARK: - Video Frame Capture

extension CameraManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard isRunning, let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        if let onLiveFrame {
            onLiveFrame(imageBuffer)
            return
        }
        let now = Date()
        guard now.timeIntervalSince(lastCaptureTime) >= frameInterval else { return }
        lastCaptureTime = now

        let id = generation
        processingQueue.async { [weak self, context, jpegQuality] in
            let ciImage = CIImage(cvPixelBuffer: imageBuffer)
            guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return }
            let uiImage = UIImage(cgImage: cgImage)
            guard let jpegData = uiImage.jpegData(compressionQuality: jpegQuality) else { return }
            DispatchQueue.main.async {
                guard let self, self.generation == id else { return }
                self.latestFrame = jpegData
                self.latestImage = uiImage
                self.frameCount += 1
            }
        }
    }
}

// MARK: - QR/Barcode Metadata Detection

extension CameraManager: AVCaptureMetadataOutputObjectsDelegate {
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard isRunning, onLiveFrame == nil, let metadataObject = metadataObjects.first,
              let readableObject = metadataObject as? AVMetadataMachineReadableCodeObject,
              let stringValue = readableObject.stringValue else { return }

        let now = Date()
        let codeType = readableObject.type.rawValue

        // Debounce: skip if same code detected within the debounce window
        if stringValue == lastCodeValue && now.timeIntervalSince(lastCodeTime) < codeDebounceInterval {
            return
        }

        lastCodeValue = stringValue
        lastCodeTime = now

        let detected = DetectedCode(
            type: codeType,
            value: stringValue,
            timestamp: now
        )

        lastDetectedCode = detected
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }
}

// MARK: - Camera Error

enum CameraError: LocalizedError {
    case noCameraAvailable

    var errorDescription: String? {
        switch self {
        case .noCameraAvailable:
            return "No camera available on this device"
        }
    }
}
