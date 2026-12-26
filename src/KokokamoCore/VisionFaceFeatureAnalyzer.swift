import CoreVideo
import Foundation
import ImageIO
import Vision

/// フレームバッファから顔・頭・瞳の特徴量を抽出するインターフェース。テストでは差し替える。
public protocol FaceFeatureAnalyzing: Sendable {
    func analyze(pixelBuffer: CVPixelBuffer, timestamp: TimeInterval) throws -> [FaceFeatureSample]
}

/// Apple Vision (`VNDetectFaceLandmarksRequest`) による特徴量抽出器。
///
/// 受け取った `CVPixelBuffer` は呼び出し中にメモリ上でのみ処理し、保持・保存しない。
public struct VisionFaceFeatureAnalyzer: FaceFeatureAnalyzing {
    public let orientation: CGImagePropertyOrientation
    public let blinkEARThreshold: Double

    public init(
        orientation: CGImagePropertyOrientation = .up,
        blinkEARThreshold: Double = FaceFeatureExtractor.defaultBlinkEARThreshold
    ) {
        self.orientation = orientation
        self.blinkEARThreshold = blinkEARThreshold
    }

    public func analyze(
        pixelBuffer: CVPixelBuffer,
        timestamp: TimeInterval
    ) throws -> [FaceFeatureSample] {
        let request = makeRequest()

        let handler = VNImageRequestHandler(
            cvPixelBuffer: pixelBuffer,
            orientation: orientation,
            options: [:]
        )
        try handler.perform([request])

        let observations = request.results ?? []
        let imageSize = Self.orientedImageSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer),
            orientation: orientation
        )
        return observations.map { observation in
            Self.extractSample(
                from: observation,
                imageSize: imageSize,
                timestamp: timestamp,
                blinkEARThreshold: blinkEARThreshold
            )
        }
    }

    func makeRequest() -> VNDetectFaceLandmarksRequest {
        let request = VNDetectFaceLandmarksRequest()
        request.revision = VNDetectFaceLandmarksRequestRevision3
        request.constellation = .constellation76Points
        return request
    }

    /// Vision の座標系（向き補正後の画像）に合わせた画素寸法。90 度回転する向きでは幅と高さを入れ替える。
    static func orientedImageSize(
        width: Int,
        height: Int,
        orientation: CGImagePropertyOrientation
    ) -> CGSize {
        switch orientation {
        case .left, .leftMirrored, .right, .rightMirrored:
            return CGSize(width: height, height: width)
        default:
            return CGSize(width: width, height: height)
        }
    }

    static func extractSample(
        from observation: VNFaceObservation,
        imageSize: CGSize,
        timestamp: TimeInterval,
        blinkEARThreshold: Double = FaceFeatureExtractor.defaultBlinkEARThreshold
    ) -> FaceFeatureSample {
        let box = observation.boundingBox
        let normalizedBox = NormalizedRect(
            x: Double(box.origin.x),
            y: Double(box.origin.y),
            width: Double(box.size.width),
            height: Double(box.size.height)
        )

        let landmarks = observation.landmarks
        return FaceFeatureExtractor.makeSample(
            timestamp: timestamp,
            confidence: Double(observation.confidence),
            boundingBox: normalizedBox,
            imageSize: imageSize,
            yaw: observation.yaw?.doubleValue,
            pitch: observation.pitch?.doubleValue,
            roll: observation.roll?.doubleValue,
            leftEyePoints: normalizedPoints(from: landmarks?.leftEye),
            leftPupilPoints: normalizedPoints(from: landmarks?.leftPupil),
            rightEyePoints: normalizedPoints(from: landmarks?.rightEye),
            rightPupilPoints: normalizedPoints(from: landmarks?.rightPupil),
            blinkEARThreshold: blinkEARThreshold
        )
    }

    private static func normalizedPoints(
        from region: VNFaceLandmarkRegion2D?
    ) -> [NormalizedPoint] {
        guard let region else { return [] }
        return region.normalizedPoints.map { point in
            NormalizedPoint(x: Double(point.x), y: Double(point.y))
        }
    }
}
