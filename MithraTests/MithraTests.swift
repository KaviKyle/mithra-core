import Testing
@testable import Mithra

struct MithraTests {

    @Test func example() async throws {}

    @Test func captureLayerStartsWithoutCamera() async throws {
        let layer = CaptureLayer()
        try await layer.configure(mode: .tabletop)
        #expect(!layer.isRunning)

        layer.start()
        try await Task.sleep(for: .milliseconds(200))
        #expect(layer.isRunning)

        layer.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(!layer.isRunning)
    }

}
