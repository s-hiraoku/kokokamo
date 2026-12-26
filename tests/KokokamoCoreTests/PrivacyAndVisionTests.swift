import AVFoundation
import CoreVideo
import Foundation
import Vision
import XCTest
@testable import KokokamoCore

final class PrivacyAndVisionTests: XCTestCase {
    func testDefaultCaptureConfigurationUsesLowResolutionAndLowFPS() {
        let config = CaptureConfiguration()

        XCTAssertEqual(config.resolutionPreset, .vga640x480)
        XCTAssertGreaterThanOrEqual(config.targetFPS, 10.0)
        XCTAssertLessThanOrEqual(config.targetFPS, 15.0)
        XCTAssertEqual(config.noFaceTimeout, 0.5, accuracy: 1e-9)
    }

    func testCaptureSessionAppliesVGA640x480Preset() {
        let session = AVCaptureSession()
        AVFoundationCameraSession.applyResolutionPreset(.vga640x480, to: session)

        XCTAssertEqual(session.sessionPreset, .vga640x480)
    }

    func testVisionExtractsPoseAndBoundingBoxFromVNFaceObservation() throws {
        let observation = VNFaceObservation(
            requestRevision: VNDetectFaceLandmarksRequestRevision3,
            boundingBox: CGRect(x: 0.25, y: 0.20, width: 0.50, height: 0.60),
            roll: NSNumber(value: 0.08),
            yaw: NSNumber(value: -0.15),
            pitch: NSNumber(value: 0.10)
        )

        let sample = VisionFaceFeatureAnalyzer.extractSample(
            from: observation,
            imageSize: CGSize(width: 640, height: 480),
            timestamp: 4.25
        )

        XCTAssertEqual(sample.timestamp, 4.25)
        XCTAssertEqual(sample.boundingBox, NormalizedRect(x: 0.25, y: 0.20, width: 0.50, height: 0.60))
        XCTAssertEqual(sample.faceCenter, NormalizedPoint(x: 0.50, y: 0.50))
        XCTAssertEqual(sample.faceArea, 0.30, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(sample.headPose.yaw), -0.15, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(sample.headPose.pitch), 0.10, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(sample.headPose.roll), 0.08, accuracy: 1e-9)
        XCTAssertTrue(sample.quality.hasCompleteHeadPose)

        let missingPitch = VNFaceObservation(
            requestRevision: VNDetectFaceLandmarksRequestRevision3,
            boundingBox: CGRect(x: 0.25, y: 0.20, width: 0.50, height: 0.60),
            roll: nil,
            yaw: NSNumber(value: 0.0),
            pitch: nil
        )
        let partialSample = VisionFaceFeatureAnalyzer.extractSample(
            from: missingPitch,
            imageSize: CGSize(width: 640, height: 480),
            timestamp: 5.0
        )
        XCTAssertEqual(partialSample.headPose.yaw, 0.0)
        XCTAssertNil(partialSample.headPose.pitch)
        XCTAssertNil(partialSample.headPose.roll)
        XCTAssertFalse(partialSample.quality.hasCompleteHeadPose)
    }

    func testVisionImageSizeSwapsDimensionsForRotatedOrientations() {
        XCTAssertEqual(
            VisionFaceFeatureAnalyzer.orientedImageSize(width: 640, height: 480, orientation: .up),
            CGSize(width: 640, height: 480)
        )
        XCTAssertEqual(
            VisionFaceFeatureAnalyzer.orientedImageSize(width: 640, height: 480, orientation: .right),
            CGSize(width: 480, height: 640)
        )
    }

    func testVisionAnalyzerConfigures76PointLandmarksRequest() {
        let analyzer = VisionFaceFeatureAnalyzer()
        let request = analyzer.makeRequest()

        XCTAssertEqual(request.revision, VNDetectFaceLandmarksRequestRevision3)
        XCTAssertEqual(request.constellation, .constellation76Points)
    }

    func testCaptureAndVisionSourcesContainNoDiskPersistenceOrNetworkAPIs() throws {
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent() // KokokamoCoreTests
            .deletingLastPathComponent() // tests
            .deletingLastPathComponent() // repo root
        let coreDir = repoRoot.appendingPathComponent("src/KokokamoCore")

        let pipelineFiles = [
            "CameraDevice.swift",
            "FaceFeatureSample.swift",
            "FaceTrackingLogic.swift",
            "CaptureLifecycle.swift",
            "SystemPowerAndLockObserver.swift",
            "VisionFaceFeatureAnalyzer.swift",
            "AVFoundationCameraCapture.swift",
            "FaceCapturePipeline.swift",
        ]

        let forbiddenTokens = [
            "FileManager",
            "write(to:",
            "AVAssetWriter",
            "AVCaptureMovieFileOutput",
            "AVCapturePhotoOutput",
            "CGImageDestination",
            "URLSession",
            "NWConnection",
        ]

        for filename in pipelineFiles {
            let fileURL = coreDir.appendingPathComponent(filename)
            let source = try String(contentsOf: fileURL, encoding: .utf8)
            for token in forbiddenTokens {
                XCTAssertFalse(
                    source.contains(token),
                    "\(filename) must not reference disk/network API '\(token)'"
                )
            }
        }
    }
}
