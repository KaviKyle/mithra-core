//  Mode Selection Plan, Phase 0 acceptance: each mode's configuration values.
import Testing
import Foundation
@testable import Mithra

struct ActivityModeTests {

    @Test func captureConfigurationMatchesPlan() {
        #expect(ActivityMode.screenPlay.frameRate == 30)
        #expect(ActivityMode.tabletop.frameRate == 30)
        #expect(ActivityMode.activePlay.frameRate == 15)
        #expect(ActivityMode.allCases.allSatisfy { $0.maxFaces == 1 })
    }

    @Test func behavioralConfigurationMatchesPlan() {
        // Face dominance + gaze as engagement proxy: tabletop only.
        #expect(ActivityMode.tabletop.faceDominant)
        #expect(!ActivityMode.screenPlay.faceDominant)
        #expect(!ActivityMode.activePlay.faceDominant)
        #expect(ActivityMode.tabletop.usesGazeAsEngagement)
        #expect(!ActivityMode.screenPlay.usesGazeAsEngagement)
        #expect(!ActivityMode.activePlay.usesGazeAsEngagement)

        // Face-lost tolerance: 3s tabletop, 10s elsewhere.
        #expect(ActivityMode.tabletop.faceLostWarningSeconds == 3.0)
        #expect(ActivityMode.screenPlay.faceLostWarningSeconds == 10.0)
        #expect(ActivityMode.activePlay.faceLostWarningSeconds == 10.0)
    }

    @Test func therapistFacingStringsExist() {
        for mode in ActivityMode.allCases {
            #expect(!mode.displayName.isEmpty)
            #expect(!mode.icon.isEmpty)
            #expect(!mode.placementHint.isEmpty)
        }
        #expect(ActivityMode.allCases.count == 3, "hard rule: three modes maximum")
    }

    @Test func modeRoundTripsThroughPersistence() {
        for mode in ActivityMode.allCases {
            #expect(ActivityMode(rawValue: mode.rawValue) == mode)
        }
    }
}
