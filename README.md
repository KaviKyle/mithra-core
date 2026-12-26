# Mithra Core

Mithra Core contains the camera capture code for Mithra. Additional processing, analysis, and application components will be added in the stages below.

## Current contents

- **CaptureLayer**: Camera setup, frame delivery, camera selection, frame counters, and synthetic frames when a camera is unavailable.
- **ActivityMode**: Camera and session settings for each activity type.
- **DataModels**: Camera states, errors, and shared data structures.
- **Tests**: Capture and activity-mode tests.
- **Documentation**: Capture layer documentation.

## Plan

- [x] Stage 1: CaptureLayer - Camera input, frame delivery, and capture settings.
- [ ] Stage 2: ProcessingLayer and EyeTrackingLayer — Face processing, eye-region extraction, blink detection, and heuristic gaze tracking.
- [ ] Stage 3: FeatureEngineeringLayer and StressClassifier — Feature construction, baseline handling, and heuristic stress scoring.
- [ ] Stage 4: Session lifecycle and app components — Sessions, privacy, user interfaces, reports, dashboards, and Watch support.
- [ ] Stage 5: MithraTrainer — Guided data collection, labeling, and session export tools.
- [ ] Stage 6: ML training and Core ML integration — Model training, evaluation, conversion, and app integration.
