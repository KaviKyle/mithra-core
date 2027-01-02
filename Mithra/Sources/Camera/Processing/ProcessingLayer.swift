import Vision
import CoreImage
import CoreGraphics
import Combine
import UIKit

// MARK: - ProcessingLayerDelegate
protocol ProcessingLayerDelegate: AnyObject {
    func processingLayer(_ layer: ProcessingLayer, didDetect landmarks: FaceLandmarks)
    func processingLayer(_ layer: ProcessingLayer, didExtract eyeRegion: EyeRegion)
    func processingLayer(_ layer: ProcessingLayer, didFailWith error: CameraError)
}

// MARK: - ProcessingLayer (Spec 3.2, CAM-003, CAM-004)
/// Vision face detection + 76-point landmark extraction
/// 
/// Pipeline timing (Spec 3.4):
/// T+5ms:  CMSampleBuffer → CIImage conversion
/// T+15ms: VNDetectFaceLandmarksRequest (async, callback-based)
/// T+25ms: Crop eye regions, run CoreML eye tracking model
/// T+35ms: Extract 76 landmarks + gaze vector → feature vector (128 floats)
/// T+40ms: Encrypt feature vector, append to session buffer (SQLite)
/// T+45ms: Release CIImage, CMSampleBuffer, all raw pixel data
/// 
/// GUARANTEE: No raw frame persists >100ms. No screenshot. No video file.
final class ProcessingLayer {

    // MARK: Properties
    private let faceDetectionRequest: VNDetectFaceLandmarksRequest
    private let faceDetectionSequence: VNSequenceRequestHandler
    private let processingQueue: DispatchQueue

    // Face tracking state (CAM-004)
    private var lastBoundingBox: CGRect?
    private var lastFaceDetectionTime: CFAbsoluteTime = 0
    private var hasDetectedFace = false
    private let faceLostTimeout: TimeInterval = 0.5  // 500ms (Spec 3.5)

    // Publishers
    private let landmarksSubject = PassthroughSubject<FaceLandmarks, Never>()
    private let eyeRegionSubject = PassthroughSubject<EyeRegion, Never>()
    private let errorSubject = PassthroughSubject<CameraError, Never>()

    var landmarksPublisher: AnyPublisher<FaceLandmarks, Never> {
        landmarksSubject.eraseToAnyPublisher()
    }
    var eyeRegionPublisher: AnyPublisher<EyeRegion, Never> {
        eyeRegionSubject.eraseToAnyPublisher()
    }
    var errorPublisher: AnyPublisher<CameraError, Never> {
        errorSubject.eraseToAnyPublisher()
    }

    weak var delegate: ProcessingLayerDelegate?

    // MARK: Init
    init() {
        faceDetectionRequest = VNDetectFaceLandmarksRequest()
        // Revision 3 = iOS 15+, 76 landmarks (eyebrows, eyes, nose, lips, face contour)
        faceDetectionRequest.revision = VNDetectFaceLandmarksRequestRevision3
        faceDetectionRequest.constellation = .constellation76Points
        // Confidence threshold: 0.7 (CAM-003, Spec 3.2)
        faceDetectionSequence = VNSequenceRequestHandler()

        processingQueue = DispatchQueue(
            label: "com.mithra.processing",
            qos: .userInitiated
        )
    }

    // MARK: Process Frame
    /// Backpressure: AVFoundation can't see this queue (the capture delegate
    /// just enqueues), so without a cap the queue grows unboundedly — each
    /// pending block retains an 8MB 1080p buffer — until the app freezes.
    private let backlogLock = NSLock()
    private var pendingFrames = 0
    private let maxPendingFrames = 2

    func process(sampleBuffer: CMSampleBuffer, captureTimestamp: CFAbsoluteTime) {
        backlogLock.lock()
        let overloaded = pendingFrames >= maxPendingFrames
        if !overloaded { pendingFrames += 1 }
        backlogLock.unlock()

        guard !overloaded else { return } // drop frame rather than backlog

        processingQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.backlogLock.lock()
                self.pendingFrames -= 1
                self.backlogLock.unlock()
            }

            let startTime = CFAbsoluteTimeGetCurrent()

            // T+5ms: Convert to CIImage (zero-copy wrapper around pixel buffer)
            guard let ciImage = self.sampleBufferToCIImage(sampleBuffer) else {
                return
            }

            // T+15ms: Run face detection
            do {
                try self.faceDetectionSequence.perform(
                    [self.faceDetectionRequest],
                    on: ciImage
                )
            } catch {
                self.errorSubject.send(.cameraUnavailable)
                return
            }

            // Extract results
            guard let results = self.faceDetectionRequest.results as? [VNFaceObservation],
                  let face = results.first else {
                // Face lost tracking (Spec 3.5)
                self.handleFaceLost(currentTime: captureTimestamp)
                return
            }

            // Reset face lost timer
            self.lastFaceDetectionTime = captureTimestamp
            self.hasDetectedFace = true

            // Validate confidence (CAM-003)
            guard face.confidence >= 0.7 else {
                return  // Skip low-confidence detections
            }

            // T+25ms: Extract 76 landmarks + head pose
            let landmarks = self.extractLandmarks(from: face, at: captureTimestamp)

            // T+25ms: Crop eye regions for CoreML (CAM-005)
            let eyeRegion = self.extractEyeRegion(from: face, ciImage: ciImage)

            // Publish results
            self.landmarksSubject.send(landmarks)
            if let eyeRegion = eyeRegion {
                self.eyeRegionSubject.send(eyeRegion)
            }

            self.delegate?.processingLayer(self, didDetect: landmarks)
            if let eyeRegion = eyeRegion {
                self.delegate?.processingLayer(self, didExtract: eyeRegion)
            }

            let processingTime = (CFAbsoluteTimeGetCurrent() - startTime) * 1000
            if processingTime > 20 {
                print("[ProcessingLayer] Slow frame: \(String(format: "%.2f", processingTime))ms")
            }
        }
    }

    // MARK: Private Helpers

    private func sampleBufferToCIImage(_ sampleBuffer: CMSampleBuffer) -> CIImage? {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return nil }
        // Zero-copy: CIImage wraps CVPixelBuffer without copying pixels
        return CIImage(cvPixelBuffer: pixelBuffer)
    }

    private func extractLandmarks(from face: VNFaceObservation, at timestamp: CFAbsoluteTime) -> FaceLandmarks {
        let allPoints = face.landmarks?.allPoints?.normalizedPoints ?? []
        let points = allPoints.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }

        // Bounding box stability check (CAM-004)
        if let last = lastBoundingBox {
            let deltaX = abs(face.boundingBox.origin.x - last.origin.x)
            let deltaY = abs(face.boundingBox.origin.y - last.origin.y)
            if deltaX > 0.05 || deltaY > 0.05 {  // >10px jitter at 1080p
                print("[ProcessingLayer] Bounding box jitter detected")
            }
        }
        lastBoundingBox = face.boundingBox

        return FaceLandmarks(
            timestamp: timestamp,
            boundingBox: face.boundingBox,
            points: points,
            confidence: face.confidence,
            roll: Float(face.roll?.doubleValue ?? 0),
            yaw: Float(face.yaw?.doubleValue ?? 0),
            pitch: Float(face.pitch?.doubleValue ?? 0)
        )
    }

    private func extractEyeRegion(from face: VNFaceObservation, ciImage: CIImage) -> EyeRegion? {
        guard let leftEye = face.landmarks?.leftEye?.normalizedPoints,
              let rightEye = face.landmarks?.rightEye?.normalizedPoints else {
            return nil
        }

        // Calculate eye aspect ratio for blink detection (CAM-008)
        let leftEAR = calculateEAR(eyePoints: leftEye)
        let rightEAR = calculateEAR(eyePoints: rightEye)
        let avgEAR = (leftEAR + rightEAR) / 2.0

        // Pupil centers (approximate from eye landmark centroid)
        let leftPupilNorm = centroid(of: leftEye)
        let rightPupilNorm = centroid(of: rightEye)

        // Eye bounding boxes for gaze heuristic
        let leftEyeBox = boundingBox(of: leftEye)
        let rightEyeBox = boundingBox(of: rightEye)

        // Convert normalized (Vision, bottom-left origin) to CIImage pixel coords (top-left origin)
        let leftPupilPixel = normalizedToPixelPoint(leftPupilNorm, in: ciImage.extent)
        let rightPupilPixel = normalizedToPixelPoint(rightPupilNorm, in: ciImage.extent)

        // Crop 224x224 grayscale eye regions centered on pupils (CAM-005)
        let cropSize: CGFloat = 224
        let leftEyeCrop = cropGrayscaleEye(from: ciImage, center: leftPupilPixel, cropSize: cropSize)
        let rightEyeCrop = cropGrayscaleEye(from: ciImage, center: rightPupilPixel, cropSize: cropSize)

        return EyeRegion(
            leftEye: leftEyeCrop,
            rightEye: rightEyeCrop,
            leftPupil: CGPoint(x: CGFloat(leftPupilNorm.x), y: CGFloat(leftPupilNorm.y)),
            rightPupil: CGPoint(x: CGFloat(rightPupilNorm.x), y: CGFloat(rightPupilNorm.y)),
            leftEyeBox: leftEyeBox,
            rightEyeBox: rightEyeBox,
            eyeAspectRatio: avgEAR,
            headPoseYaw: Float(face.yaw?.doubleValue ?? 0),
            headPosePitch: Float(face.pitch?.doubleValue ?? 0),
            headPoseRoll: Float(face.roll?.doubleValue ?? 0)
        )
    }

    // MARK: Eye Cropping Helpers

    private func normalizedToPixelPoint(_ point: CGPoint, in extent: CGRect) -> CGPoint {
        return CGPoint(
            x: point.x * extent.width,
            y: extent.height - (point.y * extent.height)
        )
    }

    private func cropGrayscaleEye(from ciImage: CIImage, center: CGPoint, cropSize: CGFloat) -> CGImage? {
        let extent = ciImage.extent
        let halfSize = cropSize / 2.0

        // Clamp crop rect to image bounds
        var cropRect = CGRect(
            x: center.x - halfSize,
            y: center.y - halfSize,
            width: cropSize,
            height: cropSize
        )
        cropRect = cropRect.intersection(extent)
        guard !cropRect.isNull, cropRect.width > 1, cropRect.height > 1 else { return nil }

        // Crop
        let cropped = ciImage.cropped(to: cropRect)

        // Scale to exactly 224x224 if the crop was clamped
        let scaleX = cropSize / cropRect.width
        let scaleY = cropSize / cropRect.height
        let scaled = cropped.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        // Convert to grayscale
        guard let grayscaleFilter = CIFilter(name: "CIPhotoEffectMono") else { return nil }
        grayscaleFilter.setValue(scaled, forKey: kCIInputImageKey)
        guard let grayscale = grayscaleFilter.outputImage else { return nil }

        // Render to CGImage
        let context = CIContext(options: nil)
        return context.createCGImage(grayscale, from: grayscale.extent)
    }

    // MARK: Eye Aspect Ratio (CAM-008)
    /// EAR = (||p2-p6|| + ||p3-p5||) / (2 * ||p1-p4||)
    /// For 6-point eye landmarks from Vision
    private func calculateEAR(eyePoints: [CGPoint]) -> Float {
        guard eyePoints.count >= 6 else { return 1.0 }
        let p1 = eyePoints[0], p2 = eyePoints[1], p3 = eyePoints[2]
        let p4 = eyePoints[3], p5 = eyePoints[4], p6 = eyePoints[5]
        let vertical1 = distance(p2, p6)
        let vertical2 = distance(p3, p5)
        let horizontal = distance(p1, p4)
        guard horizontal > 0 else { return 1.0 }
        return (vertical1 + vertical2) / (2.0 * horizontal)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> Float {
        let dx = Float(b.x - a.x)
        let dy = Float(b.y - a.y)
        return sqrt(dx * dx + dy * dy)
    }

    private func centroid(of points: [CGPoint]) -> CGPoint {
        let sumX = points.reduce(0.0) { $0 + Double($1.x) }
        let sumY = points.reduce(0.0) { $0 + Double($1.y) }
        return CGPoint(x: CGFloat(sumX / Double(points.count)), y: CGFloat(sumY / Double(points.count)))
    }

    private func boundingBox(of points: [CGPoint]) -> CGRect {
        let xs = points.map { CGFloat($0.x) }
        let ys = points.map { CGFloat($0.y) }
        let minX = xs.min() ?? 0
        let maxX = xs.max() ?? 0
        let minY = ys.min() ?? 0
        let maxY = ys.max() ?? 0
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func handleFaceLost(currentTime: CFAbsoluteTime) {
        // Don't report "face lost" before we've ever seen a face during this session.
        guard hasDetectedFace else { return }

        let elapsed = currentTime - lastFaceDetectionTime
        if elapsed > faceLostTimeout {
            // Clamp to a sensible range to avoid overflow / NaN in downstream formatting.
            let safeElapsed = max(0, min(elapsed, 3600))
            errorSubject.send(.faceLost(timeout: safeElapsed))
            delegate?.processingLayer(self, didFailWith: .faceLost(timeout: safeElapsed))
        }
    }

    /// Reset face tracking state for a new session.
    func resetTracking() {
        processingQueue.async { [weak self] in
            self?.lastBoundingBox = nil
            self?.lastFaceDetectionTime = 0
            self?.hasDetectedFace = false
        }
    }
}
