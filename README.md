# Mithra Core

Mithra Core contains camera capture and processing code for Mithra. Additional analysis and application components will be added in the stages below.

## Current contents

- **CaptureLayer**: Camera setup, frame delivery, camera selection, frame counters, and synthetic frames when a camera is unavailable.
- **ProcessingLayer**: On-device face detection, facial-landmark extraction, eye-region preparation, and frame-quality controls.
- **ActivityMode**: Camera and session settings for each activity type.
- **DataModels**: Camera states, errors, and shared data structures.
- **Tests**: Capture and activity-mode tests.
- **Documentation**: Capture and processing layer documentation.

## Capture Layer

`CaptureLayer` owns the `AVCaptureSession` and delivers camera frames to the processing pipeline. Configuration and session control run on a dedicated serial queue to avoid blocking the main thread.

### Camera configuration

- Captures 1920×1080 video in 32-bit BGRA format for zero-copy downstream processing.
- Uses the frame rate supplied by `ActivityMode`: 30 fps for screen play and tabletop activities, or 15 fps for active play.
- Supports front and rear wide-angle cameras; camera changes take effect on the next `configure(mode:)` call.
- Configures portrait orientation, continuous autofocus and exposure, and automatic video stabilization when supported.
- Discards late video frames to limit latency and prevent capture backlogs.

### Frame delivery and session control

- Forwards each `CMSampleBuffer` and capture timestamp directly to `CaptureLayerDelegate` without copying pixel data.
- Provides asynchronous `configure(mode:)` and camera switching, plus `start()` and `stop()` session controls.
- Tracks delivered and dropped frame counts through the `stats` property.
- Removes previous inputs and outputs when reconfiguring an existing session.

### Synthetic feed

When camera hardware is unavailable or real-camera setup fails, `CaptureLayer` generates 1280×720 BGRA synthetic frames at the configured frame rate. This allows development and testing on the iOS Simulator and other environments without camera hardware. Synthetic frames support pipeline testing only; they do not provide clinical validation or evidence of accuracy.

## Processing Layer

`ProcessingLayer` consumes `CMSampleBuffer` frames and capture timestamps from the capture pipeline. It wraps each pixel buffer in a zero-copy `CIImage` and processes frames on a dedicated serial queue using Apple Vision and Core Image.

### Outputs

- **FaceLandmarks**: A 76-point facial constellation, normalized bounding box, detection confidence, and roll, yaw, and pitch head pose.
- **EyeRegion**: Clamped and scaled 224×224 grayscale eye crops, estimated pupil centers, normalized eye bounding boxes, eye aspect ratio, and head pose.

Results are exposed through Combine publishers and `ProcessingLayerDelegate` callbacks for downstream eye-tracking and feature-engineering components.

### Quality and performance controls

- Uses a revision 3 `VNDetectFaceLandmarksRequest` with the 76-point constellation.
- Skips detections below 0.7 confidence.
- Limits pending work to two frames and drops incoming frames when overloaded, preventing unbounded buffer retention.
- Logs processing times above 20 ms and normalized bounding-box origin changes above 0.05.
- Emits `faceLost` after 500 ms without a detection once a face has been acquired.
- Supports resetting face-tracking state between sessions.

Processing runs on-device. This layer produces geometric inputs for downstream analysis; it does not classify stress or emotional states.

## Plan

- [x] Stage 1: CaptureLayer - Camera input, frame delivery, and capture settings.
- [x] Stage 2: ProcessingLayer and EyeTrackingLayer — Face processing, eye-region extraction, blink detection, and heuristic gaze tracking.
- [ ] Stage 3: FeatureEngineeringLayer and StressClassifier — Feature construction, baseline handling, and heuristic stress scoring.
- [ ] Stage 4: Session lifecycle and app components — Sessions, privacy, user interfaces, reports, dashboards, and Watch support.
- [ ] Stage 5: MithraTrainer — Guided data collection, labeling, and session export tools.
- [ ] Stage 6: ML training and Core ML integration — Model training, evaluation, conversion, and app integration.
