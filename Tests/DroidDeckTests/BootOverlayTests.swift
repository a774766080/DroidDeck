import Foundation
import Testing
@testable import DroidDeckCore

struct BootOverlayTests {

    @Test("BootProgressModel advances monotonically and reaches 100% on ready")
    func bootProgressMonotonicity() {
        var model = BootProgressModel(stage: .connectingEngine)
        #expect(model.stage == .connectingEngine)
        #expect(model.percentage >= 0 && model.percentage < 20)

        var last = model.progress
        for _ in 0..<20 {
            model.tick(dt: 0.1)
            #expect(model.progress >= last)
            #expect(model.progress <= BootStage.connectingEngine.ceilingProgress)
            last = model.progress
        }

        model.advance(to: .startingServices)
        #expect(model.stage == .startingServices)
        // Attempting to regress to an earlier stage must be ignored.
        model.advance(to: .bootingKernel)
        #expect(model.stage == .startingServices)

        for _ in 0..<30 {
            model.tick(dt: 0.1)
            #expect(model.progress >= last)
            #expect(model.progress <= BootStage.startingServices.ceilingProgress)
            last = model.progress
        }
        #expect(model.progress >= BootStage.startingServices.floorProgress)

        model.advance(to: .ready)
        #expect(model.progress == 1.0)
        #expect(model.percentage == 100)
    }

    @Test("FrameLuminanceProbe distinguishes blank black frames from rendered Android frames")
    func blankFrameDetection() {
        let width = 64
        let height = 64

        // Pitch black RGBA8888 with alpha=255
        var black = Data(count: width * height * 4)
        for i in stride(from: 3, to: black.count, by: 4) { black[i] = 255 }
        #expect(FrameLuminanceProbe.isBlankPixels(black, width: width, height: height) == true)

        // Rendered frame with bright UI content
        var lit = black
        for i in stride(from: 0, to: lit.count, by: 4) {
            lit[i] = 180
            lit[i + 1] = 210
            lit[i + 2] = 240
            lit[i + 3] = 255
        }
        #expect(FrameLuminanceProbe.isBlankPixels(lit, width: width, height: height) == false)

        // Undersized / truncated frame treated safely as blank
        #expect(FrameLuminanceProbe.isBlankPixels(Data(repeating: 255, count: 64), width: 4, height: 4) == true)
    }

    @Test("BootOverlayView formats Android API targets into human-readable labels")
    @MainActor
    func friendlyAndroidVersionFormatting() {
        #expect(BootOverlayView.friendlyAndroidVersion(target: "android-25") == "Android 7.1")
        #expect(BootOverlayView.friendlyAndroidVersion(target: "android-31") == "Android 12")
        #expect(BootOverlayView.friendlyAndroidVersion(target: "android-34") == "Android 14")
        #expect(BootOverlayView.friendlyAndroidVersion(target: "android-35") == "Android 15")
    }
}
