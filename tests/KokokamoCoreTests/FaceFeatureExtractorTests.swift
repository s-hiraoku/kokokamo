import XCTest
@testable import KokokamoCore

final class FaceFeatureExtractorTests: XCTestCase {
    private func openEyeContour(originX: Double, originY: Double, width: Double, height: Double) -> [NormalizedPoint] {
        let midY = originY + height / 2.0
        return [
            NormalizedPoint(x: originX, y: midY),
            NormalizedPoint(x: originX + width * 0.25, y: originY + height),
            NormalizedPoint(x: originX + width * 0.75, y: originY + height),
            NormalizedPoint(x: originX + width, y: midY),
            NormalizedPoint(x: originX + width * 0.75, y: originY),
            NormalizedPoint(x: originX + width * 0.25, y: originY),
        ]
    }

    func testExtractsPoseBoundingBoxAndNormalizedPupilPositions() throws {
        let leftEye = openEyeContour(originX: 0.20, originY: 0.60, width: 0.20, height: 0.06)
        let leftPupil = [NormalizedPoint(x: 0.30, y: 0.63)] // exact center -> (0.5, 0.5)

        let rightEye = openEyeContour(originX: 0.60, originY: 0.60, width: 0.20, height: 0.06)
        let rightPupil = [NormalizedPoint(x: 0.75, y: 0.645)] // (0.75, 0.75)

        let sample = FaceFeatureExtractor.makeSample(
            timestamp: 12.5,
            confidence: 0.96,
            boundingBox: NormalizedRect(x: 0.3, y: 0.2, width: 0.4, height: 0.5),
            imageSize: CGSize(width: 500, height: 400), // face box = 200 x 200 px
            yaw: 0.12,
            pitch: -0.05,
            roll: 0.0,
            leftEyePoints: leftEye,
            leftPupilPoints: leftPupil,
            rightEyePoints: rightEye,
            rightPupilPoints: rightPupil
        )

        XCTAssertEqual(sample.timestamp, 12.5)
        XCTAssertEqual(sample.confidence, 0.96, accuracy: 1e-9)

        XCTAssertEqual(try XCTUnwrap(sample.headPose.yaw), 0.12, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(sample.headPose.pitch), -0.05, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(sample.headPose.roll), 0.0, accuracy: 1e-9)
        XCTAssertTrue(sample.quality.hasCompleteHeadPose)

        XCTAssertEqual(sample.faceCenter.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(sample.faceCenter.y, 0.45, accuracy: 1e-9)
        XCTAssertEqual(sample.faceSize.width, 0.4, accuracy: 1e-9)
        XCTAssertEqual(sample.faceSize.height, 0.5, accuracy: 1e-9)
        XCTAssertEqual(sample.faceArea, 0.2, accuracy: 1e-9)

        let leftPos = try XCTUnwrap(sample.leftEye?.pupilRelativePosition)
        XCTAssertEqual(leftPos.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(leftPos.y, 0.5, accuracy: 1e-9)

        let rightPos = try XCTUnwrap(sample.rightEye?.pupilRelativePosition)
        XCTAssertEqual(rightPos.x, 0.75, accuracy: 1e-9)
        XCTAssertEqual(rightPos.y, 0.75, accuracy: 1e-9)

        // EAR = (0.06 + 0.06) / (2 * 0.20) = 0.30
        XCTAssertEqual(try XCTUnwrap(sample.quality.leftEyeAspectRatio), 0.30, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(sample.quality.rightEyeAspectRatio), 0.30, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(sample.quality.averageEyeAspectRatio), 0.30, accuracy: 1e-9)
        XCTAssertTrue(sample.quality.hasLeftPupil)
        XCTAssertTrue(sample.quality.hasRightPupil)
        XCTAssertFalse(sample.quality.isLikelyBlinking)
    }

    func testEyeAspectRatioUsesPixelProportionsForNonSquareImageAndFaceBox() throws {
        // Face box = 0.25 * 640 x 0.5 * 480 = 160 x 240 px -> vertical scale 1.5
        let eye = openEyeContour(originX: 0.20, originY: 0.60, width: 0.20, height: 0.02)

        let sample = FaceFeatureExtractor.makeSample(
            timestamp: 3.0,
            confidence: 0.9,
            boundingBox: NormalizedRect(x: 0.3, y: 0.2, width: 0.25, height: 0.5),
            imageSize: CGSize(width: 640, height: 480),
            yaw: 0.0,
            pitch: 0.0,
            roll: 0.0,
            leftEyePoints: eye,
            leftPupilPoints: [NormalizedPoint(x: 0.30, y: 0.615)],
            rightEyePoints: [],
            rightPupilPoints: []
        )

        // Raw EAR would be 0.10 (< 0.15); in pixels it is 4.8 px / 32 px = 0.15
        XCTAssertEqual(try XCTUnwrap(sample.quality.leftEyeAspectRatio), 0.15, accuracy: 1e-9)
        let pupil = try XCTUnwrap(sample.leftEye?.pupilRelativePosition)
        XCTAssertEqual(pupil.x, 0.5, accuracy: 1e-9)
        XCTAssertEqual(pupil.y, 0.75, accuracy: 1e-9)
    }

    func testPreservesNilPoseAndSanitizesNonFiniteAngles() {
        let sample = FaceFeatureExtractor.makeSample(
            timestamp: 1.0,
            confidence: 0.8,
            boundingBox: NormalizedRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3),
            imageSize: CGSize(width: 480, height: 480),
            yaw: 0.0,
            pitch: nil,
            roll: .nan,
            leftEyePoints: [],
            leftPupilPoints: [],
            rightEyePoints: [],
            rightPupilPoints: []
        )

        XCTAssertEqual(sample.headPose.yaw, 0.0)
        XCTAssertNil(sample.headPose.pitch)
        XCTAssertNil(sample.headPose.roll)
        XCTAssertFalse(sample.quality.hasCompleteHeadPose)
        XCTAssertNil(sample.leftEye)
        XCTAssertNil(sample.rightEye)
        XCTAssertFalse(sample.quality.hasLeftPupil)
        XCTAssertFalse(sample.quality.hasRightPupil)
        XCTAssertFalse(sample.quality.isLikelyBlinking)
    }

    func testDetectsBlinkFromLowEyeAspectRatioAndMissingPupil() throws {
        // Closed eye: width = 0.20, height = 0.01 -> EAR = 0.05 < 0.15
        let closedLeft = openEyeContour(originX: 0.20, originY: 0.60, width: 0.20, height: 0.01)
        let closedRight = openEyeContour(originX: 0.60, originY: 0.60, width: 0.20, height: 0.01)

        let sample = FaceFeatureExtractor.makeSample(
            timestamp: 2.0,
            confidence: 0.9,
            boundingBox: NormalizedRect(x: 0.3, y: 0.3, width: 0.4, height: 0.4),
            imageSize: CGSize(width: 480, height: 480),
            yaw: 0.0,
            pitch: 0.0,
            roll: 0.0,
            leftEyePoints: closedLeft,
            leftPupilPoints: [],
            rightEyePoints: closedRight,
            rightPupilPoints: []
        )

        XCTAssertEqual(try XCTUnwrap(sample.quality.averageEyeAspectRatio), 0.05, accuracy: 1e-9)
        XCTAssertTrue(sample.quality.isLikelyBlinking)
        XCTAssertFalse(sample.quality.hasLeftPupil)
        XCTAssertFalse(sample.quality.hasRightPupil)
        XCTAssertNil(sample.leftEye?.pupilRelativePosition)
    }
}
