import AVFoundation
import CoreImage
import Combine
import CoreMedia

protocol CaptureLayerDelegate: AnyObject {
    func captureLayer(_ layer: CaptureLayer, didOutput sampleBuffer: CMSampleBuffer, at timestamp: CFAbsoluteTime)
}


/// AVCaptureSession setup & CMSampleBuffer delivery
/// Responsibilities:
/// - Configure rear camera at 1920x1080, 30fps (configurable to 15fps for thermal)
/// - kCVPixelFormatType_32BGRA (avoids YUV conversion overhead)
/// - Continuous auto-focus & exposure
/// - Zero-copy buffer forwarding to processing pipeline
/// - Frame drop tracking for quality metrics
///
/// Fallback: If no camera hardware is present (iOS Simulator, Mac Designed for iPad,
/// or a device without a rear camera), the layer emits synthetic BGRA frames so the
/// rest of the pipeline can still run for development and testing.
final class CaptureLayer: NSObject {

    private let session = AVCaptureSession()
    var captureSession: AVCaptureSession { session }
    private var videoInput: AVCaptureDeviceInput?
    private var videoOutput: AVCaptureVideoDataOutput?
    private let sessionQueue = DispatchQueue(label: "com.mithra.capture", qos: .userInitiated)

    private var _frameRate: Double = 30.0
    var frameRate: Double {
        get { sessionQueue.sync { _frameRate } }
        set { sessionQueue.sync { _frameRate = newValue; configureFrameRate() } }
    }

    private var _cameraPosition: AVCaptureDevice.Position = .back
    var cameraPosition: AVCaptureDevice.Position {
        get { sessionQueue.sync { _cameraPosition } }
        set { sessionQueue.sync { _cameraPosition = newValue } }
    }

    private var frameCount: UInt64 = 0
    private var droppedFrameCount: UInt64 = 0

    weak var delegate: CaptureLayerDelegate?

    private var _isRunning: Bool = false
    var isRunning: Bool { sessionQueue.sync { _isRunning } }

    private var usesSyntheticFeed = false
    private var syntheticTimer: DispatchSourceTimer?
    private var syntheticFrameIndex: UInt64 = 0

    /// Configures the capture session on the session queue so callers don't block the main thread.
    func configure(mode: ActivityMode) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume(throwing: CameraError.cameraUnavailable)
                    return
                }

                // Reset synthetic flag; we want to try a real camera each time configure is called.
                self.usesSyntheticFeed = false

                // Input: wide-angle camera at the selected position.
                // If there is no camera hardware, fall back to a synthetic feed so the
                // session can still start on the Simulator or Mac Designed for iPad.
                guard let device = AVCaptureDevice.default(
                    .builtInWideAngleCamera,
                    for: .video,
                    position: self._cameraPosition
                ) else {
                    self.usesSyntheticFeed = true
                    self._frameRate = mode.frameRate
                    self._isRunning = false
                    print("[CaptureLayer] No camera hardware; using synthetic feed")
                    continuation.resume()
                    return
                }

                do {
                    self.session.beginConfiguration()
                    defer { self.session.commitConfiguration() }

                    // Remove any previously added inputs/outputs so configure can be called repeatedly.
                    if let currentInput = self.videoInput {
                        self.session.removeInput(currentInput)
                        self.videoInput = nil
                    }
                    if let currentOutput = self.videoOutput {
                        self.session.removeOutput(currentOutput)
                        self.videoOutput = nil
                    }

                    let input = try AVCaptureDeviceInput(device: device)
                    guard self.session.canAddInput(input) else {
                        throw CameraError.cameraUnavailable
                    }
                    self.session.addInput(input)
                    self.videoInput = input

                    // Output: BGRA pixel buffer (CAM-002: zero-copy friendly)
                    let output = AVCaptureVideoDataOutput()
                    output.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                    output.setSampleBufferDelegate(self, queue: self.sessionQueue)
                    output.alwaysDiscardsLateVideoFrames = true  // keep latency low, don't backlog

                    guard self.session.canAddOutput(output) else {
                        throw CameraError.cameraUnavailable
                    }
                    self.session.addOutput(output)
                    if let connection = output.connection(with: .video) {
                        if connection.isVideoStabilizationSupported {
                            connection.preferredVideoStabilizationMode = .auto
                        }
                    }
                    self.videoOutput = output

                    // Resolution: 1920x1080 (performance vs quality balance)
                    // Could drop to 1280x720 as default
                    self.session.sessionPreset = .hd1920x1080

                    // Orientation: up (phone on desk stand, rear camera facing child)
                    if let connection = output.connection(with: .video) {
                        connection.videoOrientation = .portrait
                        connection.isVideoMirrored = (self._cameraPosition == .front)
                    }

                    // Focus & exposure
                    try device.lockForConfiguration()
                    device.focusMode = .continuousAutoFocus
                    device.exposureMode = .continuousAutoExposure
                    device.unlockForConfiguration()

                    self._frameRate = mode.frameRate
                    self.configureFrameRate()

                    continuation.resume()
                } catch {
                    // If real camera setup fails for any reason (e.g., a non-functional
                    // virtual device on some Simulator / Mac configurations), fall back to
                    // the synthetic feed so the session can still start.
                    self.usesSyntheticFeed = true
                    self._frameRate = mode.frameRate
                    self._isRunning = false
                    print("[CaptureLayer] Real camera setup failed: \(error). Using synthetic feed.")
                    continuation.resume()
                }
            }
        }
    }

    private func configureFrameRate() {
        guard let device = videoInput?.device else { return }
        do {
            try device.lockForConfiguration()
            let frameDuration = CMTime(value: 1, timescale: CMTimeScale(_frameRate))
            device.activeVideoMinFrameDuration = frameDuration
            device.activeVideoMaxFrameDuration = frameDuration
            device.unlockForConfiguration()
            print("[CaptureLayer] Frame rate set to \(_frameRate) fps")
        } catch {
            print("[CaptureLayer] Failed to set frame rate: \(error)")
        }
    }

    //  Camera Switching
    /// Updates the preferred camera position. The actual input swap happens the
    /// next time configure(mode:) is called (i.e. when the user taps Start).
    /// This avoids starting the capture session prematurely just for preview.
    func switchCamera(to position: AVCaptureDevice.Position) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume(throwing: CameraError.cameraUnavailable)
                    return
                }

                guard position != self._cameraPosition else {
                    continuation.resume()
                    return
                }

                guard AVCaptureDevice.default(
                    .builtInWideAngleCamera,
                    for: .video,
                    position: position
                ) != nil else {
                    continuation.resume(throwing: CameraError.cameraUnavailable)
                    return
                }

                self._cameraPosition = position
                print("[CaptureLayer] Camera position set to \(position == .front ? "front" : "back")")
                continuation.resume()
            }
        }
    }

    // Session Control
    func start() {
        sessionQueue.async { [weak self] in
            guard let self = self, !self._isRunning else { return }
            if self.usesSyntheticFeed {
                self.startSyntheticFeed()
                self._isRunning = true
                print("[CaptureLayer] Synthetic session started")
            } else {
                guard !self.session.isRunning else { return }
                self.session.startRunning()
                self._isRunning = true
                print("[CaptureLayer] Session started")
            }
        }
    }

    func stop() {
        sessionQueue.async { [weak self] in
            guard let self = self, self._isRunning else { return }
            if self.usesSyntheticFeed {
                self.stopSyntheticFeed()
                self._isRunning = false
                print("[CaptureLayer] Synthetic session stopped. Frames: \(self.frameCount), Dropped: \(self.droppedFrameCount)")
            } else {
                guard self.session.isRunning else { return }
                self.session.stopRunning()
                self._isRunning = false
                print("[CaptureLayer] Session stopped. Frames: \(self.frameCount), Dropped: \(self.droppedFrameCount)")
            }
        }
    }

    var stats: (frameCount: UInt64, droppedCount: UInt64) {
        sessionQueue.sync { (frameCount, droppedFrameCount) }
    }

    //  Synthetic Feed
    /// Emulates a camera feed when no camera hardware is available. Generates
    /// 1280x720 BGRA frames at the configured frame rate.
    private func startSyntheticFeed() {
        let interval = 1.0 / max(_frameRate, 1.0)
        let timer = DispatchSource.makeTimerSource(queue: sessionQueue)
        timer.schedule(deadline: .now(), repeating: interval)
        timer.setEventHandler { [weak self] in
            self?.emitSyntheticFrame()
        }
        timer.resume()
        syntheticTimer = timer
    }

    private func stopSyntheticFeed() {
        syntheticTimer?.cancel()
        syntheticTimer = nil
    }

    private func emitSyntheticFrame() {
        let width = 1280
        let height = 720
        guard let pixelBuffer = createSyntheticPixelBuffer(
            width: width,
            height: height,
            frameIndex: syntheticFrameIndex
        ) else {
            return
        }
        syntheticFrameIndex += 1
        frameCount += 1

        var formatDescription: CMVideoFormatDescription?
        let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )
        guard formatStatus == noErr, let format = formatDescription else { return }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(_frameRate)),
            presentationTimeStamp: CMTimeMakeWithSeconds(CFAbsoluteTimeGetCurrent(), preferredTimescale: 1000000000),
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let buffer = sampleBuffer else { return }

        let timestamp = CFAbsoluteTimeGetCurrent()
        delegate?.captureLayer(self, didOutput: buffer, at: timestamp)
    }

    private func createSyntheticPixelBuffer(width: Int, height: Int, frameIndex: UInt64) -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]
        let createStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard createStatus == kCVReturnSuccess, let pb = pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(pb) else { return nil }

        let bytesPerRow = CVPixelBufferGetBytesPerRow(pb)
        let offset = Int(frameIndex)
        for y in 0..<height {
            let row = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt32.self)
            for x in 0..<width {
                let r = UInt8((x + offset) % 256)
                let g = UInt8((y + offset * 2) % 256)
                let b = UInt8(((x + y) / 2 + offset * 3) % 256)
                row[x] = (UInt32(255) << 24) | (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
            }
        }
        return pb
    }
}

extension CaptureLayer: AVCaptureVideoDataOutputSampleBufferDelegate {

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // T+0ms: Buffer received from camera hardware
        let timestamp = CFAbsoluteTimeGetCurrent()
        frameCount += 1

        // Zero-copy forward: we don't retain the buffer, just pass the reference
        // The processing layer must copy what it needs immediately
        delegate?.captureLayer(self, didOutput: sampleBuffer, at: timestamp)
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didDrop sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        droppedFrameCount += 1
    }
}
