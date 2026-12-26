import Foundation
import CoreGraphics

// CameraSessionState
enum CameraSessionState: Equatable {
    case idle
    case starting
    case running
    case paused
    case error(CameraError)

    var isActive: Bool {
        switch self {
        case .running, .starting: return true
        default: return false
        }
    }
}

// CameraError (Spec 3.5)
enum CameraError: Error, Equatable {
    case cameraUnavailable
    case permissionDenied
    case thermalThrottling
    case memoryWarning
    case faceLost(timeout: TimeInterval)
    case modelLoadFailure
    case lowLight(lux: Float)

    /// Compare two errors by case, ignoring associated values.
    func isSameKind(as other: CameraError) -> Bool {
        switch (self, other) {
        case (.cameraUnavailable, .cameraUnavailable),
             (.permissionDenied, .permissionDenied),
             (.thermalThrottling, .thermalThrottling),
             (.memoryWarning, .memoryWarning),
             (.faceLost, .faceLost),
             (.modelLoadFailure, .modelLoadFailure),
             (.lowLight, .lowLight):
            return true
        default:
            return false
        }
    }

    var userMessage: String {
        switch self {
        case .cameraUnavailable:
            return "Camera is not available. Please check device settings."
        case .permissionDenied:
            return "Camera access is required. Please enable in Settings."
        case .thermalThrottling:
            return "Device is warming up. Reducing performance to protect hardware."
        case .memoryWarning:
            return "Low memory detected. Please close other apps."
        case .faceLost(let timeout):
            let safeTimeout = timeout.isFinite ? max(0, timeout) : 0
            return "Face not detected for \(Int(safeTimeout))s. Please reposition."
        case .modelLoadFailure:
            return "AI model failed to load. Please restart the app."
        case .lowLight:
            return "Lighting is too dim. Results may be less accurate."
        }
    }
}

// CaptureMode
// FaceLandmarks (Spec 3.2, 4)
/// 76 facial landmarks from Vision framework
struct FaceLandmarks: Sendable {
    let timestamp: CFAbsoluteTime  // ms since session start
    let boundingBox: CGRect        // normalized [0,1]
    let points: [CGPoint]          // 76 landmarks, normalized
    let confidence: Float          // 0.0-1.0
    let roll: Float                // head tilt radians
    let yaw: Float                 // head turn radians
    let pitch: Float               // head nod radians
}

// MARK: - GazeVector (Spec 3.3, 4)
/// Output from custom CoreML eye tracking model
struct GazeVector: Sendable {
    let timestamp: CFAbsoluteTime
    let x: Float  // -1.0 (left) to 1.0 (right)
    let y: Float  // -1.0 (up) to 1.0 (down)
    let confidence: Float
    let isBlinking: Bool
    let blinkDurationMs: Float
    let pupilDilation: Float  // relative to baseline, stress indicator
}

// FrameMetrics (Spec 4)
/// Performance & quality telemetry per frame
struct FrameMetrics: Sendable {
    let captureLatencyMs: Double      // T+0 to buffer received
    let processingLatencyMs: Double   // T+5 to landmarks extracted
    let eyeTrackingLatencyMs: Double  // T+25 to gaze vector
    let totalLatencyMs: Double        // end-to-end
    let memoryUsageMB: Double
    let thermalState: ProcessInfo.ThermalState
    let frameNumber: UInt64
}

// EyeRegion
/// Cropped eye region for CoreML input (Spec 3.3, CAM-005)
struct EyeRegion: Sendable {
    let leftEye: CGImage?      // 224x224 grayscale
    let rightEye: CGImage?     // 224x224 grayscale
    let leftPupil: CGPoint     // normalized center
    let rightPupil: CGPoint    // normalized center
    let leftEyeBox: CGRect     // normalized bounding box of left eye landmarks
    let rightEyeBox: CGRect    // normalized bounding box of right eye landmarks
    let eyeAspectRatio: Float  // EAR for blink detection (CAM-008)
    let headPoseYaw: Float     // for heuristic gaze fallback
    let headPosePitch: Float   // for heuristic gaze fallback
    let headPoseRoll: Float    // for heuristic gaze fallback
}

// StressFeatureVector
/// Encrypted feature vector for storage (Spec 3.4, CAM-010)
public struct StressFeatureVector: Codable {
    let timestamp: CFAbsoluteTime
    let landmarksHash: String      // SHA-256 of landmark data
    let gazeX: Float
    let gazeY: Float
    let blinkRate: Float           // blinks per minute
    let blinkDuration: Float       // milliseconds
    let blinkInterval: Float       // seconds since last blink
    let pupilDilationDelta: Float  // vs baseline
    let headPoseRoll: Float
    let headPoseYaw: Float
    let headPosePitch: Float
    let headPoseStability: Float
    let gazeFixation: Float        // 0-1, higher = more fixed
    let gazeDispersion: Float      // normalized gaze spread
    let auActivations: [Float]     // Facial Action Units (P1-002)
    let encryptedPayload: Data     // AES-256 encrypted raw features

    /// 28-element feature array in the order expected by MithraStressNet_v1.
    /// Indices: 0 gaze_x, 1 gaze_y, 2 blink_rate, 3 pupil_dilation_delta,
    ///          4 head_pose_roll, 5 head_pose_yaw, 6 head_pose_pitch,
    ///          7-23 au_1..au_43 + face_tension,
    ///          24 blink_duration, 25 blink_interval, 26 gaze_fixation, 27 gaze_dispersion
    var modelFeatures: [Float] {
        var features = [Float](repeating: 0, count: 28)
        features[0] = gazeX
        features[1] = gazeY
        features[2] = blinkRate
        features[3] = pupilDilationDelta
        features[4] = headPoseRoll
        features[5] = headPoseYaw
        features[6] = headPosePitch
        for i in 0..<min(auActivations.count, 18) {
            features[7 + i] = auActivations[i]
        }
        features[24] = blinkDuration
        features[25] = blinkInterval
        features[26] = gazeFixation
        features[27] = gazeDispersion
        return features
    }
}
