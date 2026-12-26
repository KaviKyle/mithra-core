import Foundation

// The mode determines device placement guidance, capture configuration, feature weighting, and face-lost tolerance
public enum ActivityMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case screenPlay
    case tabletop
    case activePlay

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .screenPlay: return "Screen Play"
        case .tabletop: return "Tabletop"
        case .activePlay: return "Active Play"
        }
    }

    public var icon: String {
        switch self {
        case .screenPlay: return "puzzlepiece.fill"
        case .tabletop: return "person.2.fill"
        case .activePlay: return "figure.run"
        }
    }

    public var placementHint: String {
        switch self {
        case .screenPlay: return "Device on a stand beside the child's screen"
        case .tabletop: return "Device between child and therapist"
        case .activePlay: return "Device 1.5–2 m back, wide view of play area"
        }
    }

    // Capture configuration (absorbs old CaptureMode duties)

    public var frameRate: Double {
        switch self {
        case .activePlay: return 15.0  // motion features are temporally coarse
        default: return 30.0
        }
    }

    public var maxFaces: Int { 1 }

    /// Face vector at full weight drives scoring.
    public var faceDominant: Bool { self == .tabletop }

    /// Gaze stability counts toward engagement. Off outside tabletop —
    /// person look at the task, their hands, the room, not the camera.
    public var usesGazeAsEngagement: Bool { self == .tabletop }

    /// Seconds without a face before the system flags it.
    public var faceLostWarningSeconds: Double {
        faceDominant ? 3.0 : 10.0
    }
}
