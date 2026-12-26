import XCTest
@testable import KokokamoCore

final class FaceTrackingLogicTests: XCTestCase {
    private func makeSample(
        timestamp: TimeInterval = 0,
        centerX: Double,
        centerY: Double,
        width: Double,
        height: Double,
        confidence: Double = 0.9
    ) -> FaceFeatureSample {
        FaceFeatureExtractor.makeSample(
            timestamp: timestamp,
            confidence: confidence,
            boundingBox: NormalizedRect(
                x: centerX - width / 2.0,
                y: centerY - height / 2.0,
                width: width,
                height: height
            ),
            imageSize: CGSize(width: 640, height: 480),
            yaw: 0,
            pitch: 0,
            roll: 0,
            leftEyePoints: [],
            leftPupilPoints: [],
            rightEyePoints: [],
            rightPupilPoints: []
        )
    }

    // MARK: - PrimaryFaceSelector

    func testPrimaryFacePrefersCenteredWhenEqualSize() {
        let centered = makeSample(centerX: 0.5, centerY: 0.5, width: 0.25, height: 0.25)
        let offCenter = makeSample(centerX: 0.15, centerY: 0.5, width: 0.25, height: 0.25)

        XCTAssertEqual(PrimaryFaceSelector.selectPrimary(from: [offCenter, centered]), centered)
    }

    func testPrimaryFacePrefersLargerWhenEquidistantFromCenter() {
        let large = makeSample(centerX: 0.4, centerY: 0.5, width: 0.30, height: 0.30)
        let small = makeSample(centerX: 0.6, centerY: 0.5, width: 0.15, height: 0.15)

        XCTAssertEqual(PrimaryFaceSelector.selectPrimary(from: [small, large]), large)
    }

    func testPrimaryFacePrefersForegroundUserOverTinyCenteredBystander() {
        let foregroundUser = makeSample(centerX: 0.38, centerY: 0.52, width: 0.32, height: 0.34)
        let backgroundBystander = makeSample(centerX: 0.5, centerY: 0.5, width: 0.08, height: 0.08)

        XCTAssertEqual(
            PrimaryFaceSelector.selectPrimary(from: [backgroundBystander, foregroundUser]),
            foregroundUser
        )
    }

    func testPrimaryFacePrefersCenteredUserOverSlightlyLargerFarEdgePerson() {
        let centeredUser = makeSample(centerX: 0.5, centerY: 0.5, width: 0.25, height: 0.25)
        let farEdgePerson = makeSample(centerX: 0.10, centerY: 0.5, width: 0.28, height: 0.28)

        XCTAssertEqual(
            PrimaryFaceSelector.selectPrimary(from: [farEdgePerson, centeredUser]),
            centeredUser
        )
    }

    func testPrimaryFaceReturnsNilForEmptyOrZeroAreaCandidates() {
        let zeroArea = makeSample(centerX: 0.5, centerY: 0.5, width: 0, height: 0.2)

        XCTAssertNil(PrimaryFaceSelector.selectPrimary(from: []))
        XCTAssertNil(PrimaryFaceSelector.selectPrimary(from: [zeroArea]))
    }

    // MARK: - FaceTrackingStateMachine (500ms timeout)

    func testMaintainsLastStateBelow500msAndTransitionsAt500ms() {
        var machine = FaceTrackingStateMachine(noFaceTimeout: 0.5)
        XCTAssertEqual(machine.state, .noFace)

        let first = makeSample(timestamp: 1.0, centerX: 0.5, centerY: 0.5, width: 0.3, height: 0.3)
        let detected = machine.ingest(sample: first, at: 1.0)
        XCTAssertEqual(detected.state, .tracking(first))
        XCTAssertTrue(detected.shouldNotify)
        XCTAssertFalse(detected.didTransitionToNoFace)

        // First missing frame, 100ms after the last detection -> keeps tracking
        let miss0 = machine.ingest(sample: nil, at: 1.1)
        XCTAssertEqual(miss0.state, .tracking(first))
        XCTAssertFalse(miss0.shouldNotify)
        XCTAssertFalse(miss0.didTransitionToNoFace)

        // 499ms elapsed -> still keeps last tracking state
        let miss499 = machine.ingest(sample: nil, at: 1.499)
        XCTAssertEqual(miss499.state, .tracking(first))
        XCTAssertFalse(miss499.shouldNotify)
        XCTAssertFalse(miss499.didTransitionToNoFace)

        // 500ms elapsed -> transitions to .noFace and notifies once
        let miss500 = machine.ingest(sample: nil, at: 1.5)
        XCTAssertEqual(miss500.state, .noFace)
        XCTAssertTrue(miss500.shouldNotify)
        XCTAssertTrue(miss500.didTransitionToNoFace)

        // Subsequent missing frames stay .noFace without duplicate notifications
        let miss700 = machine.ingest(sample: nil, at: 1.8)
        XCTAssertEqual(miss700.state, .noFace)
        XCTAssertFalse(miss700.shouldNotify)
        XCTAssertFalse(miss700.didTransitionToNoFace)
    }

    func testRedetectionBeforeTimeoutResetsNoFaceTimer() {
        var machine = FaceTrackingStateMachine(noFaceTimeout: 0.5)
        let first = makeSample(timestamp: 0.0, centerX: 0.5, centerY: 0.5, width: 0.3, height: 0.3)
        let second = makeSample(timestamp: 0.45, centerX: 0.52, centerY: 0.5, width: 0.3, height: 0.3)

        _ = machine.ingest(sample: first, at: 0.0)
        _ = machine.ingest(sample: nil, at: 0.1)
        _ = machine.ingest(sample: nil, at: 0.4) // 300ms missing
        _ = machine.ingest(sample: second, at: 0.45) // recovered

        // Timeout restarts from 0.45 -> at 0.9 (450ms elapsed) still tracking `second`
        _ = machine.ingest(sample: nil, at: 0.5)
        let stillTracking = machine.ingest(sample: nil, at: 0.9)
        XCTAssertEqual(stillTracking.state, .tracking(second))
        XCTAssertFalse(stillTracking.didTransitionToNoFace)

        // Past 500ms since 0.45 -> transitions to .noFace
        let lost = machine.ingest(sample: nil, at: 0.96)
        XCTAssertEqual(lost.state, .noFace)
        XCTAssertTrue(lost.didTransitionToNoFace)
    }

    func testFirstMissingFrameAfterLongGapTransitionsImmediately() {
        var machine = FaceTrackingStateMachine(noFaceTimeout: 0.5)
        let first = makeSample(centerX: 0.5, centerY: 0.5, width: 0.3, height: 0.3)

        _ = machine.ingest(sample: first, at: 0.0)
        let lost = machine.ingest(sample: nil, at: 2.0)

        XCTAssertEqual(lost.state, .noFace)
        XCTAssertTrue(lost.didTransitionToNoFace)
    }

    // MARK: - FrameRateLimiter

    func testFrameRateLimiterThrottlesHighFPSStreamToTargetFPS() {
        var limiter = FrameRateLimiter(targetFPS: 15.0)
        var acceptedCount = 0

        // Simulate 1 second of 60fps frames (60 frames from t=0.0 to t=59/60)
        for index in 0..<60 {
            let timestamp = Double(index) / 60.0
            if limiter.shouldProcess(timestamp: timestamp) {
                acceptedCount += 1
            }
        }

        XCTAssertEqual(acceptedCount, 15)
    }

    func testFrameRateLimiterSupports10FPSAndReset() {
        var limiter = FrameRateLimiter(targetFPS: 10.0)

        XCTAssertTrue(limiter.shouldProcess(timestamp: 1.00))
        XCTAssertFalse(limiter.shouldProcess(timestamp: 1.05))
        XCTAssertTrue(limiter.shouldProcess(timestamp: 1.10))

        limiter.reset()
        XCTAssertTrue(limiter.shouldProcess(timestamp: 1.11))
    }
}
