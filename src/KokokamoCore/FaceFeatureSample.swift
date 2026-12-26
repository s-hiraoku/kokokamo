import Foundation

/// Vision 正規化座標系の点（[0, 1] × [0, 1]、左下原点）。
public struct NormalizedPoint: Hashable, Codable, Sendable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Vision 正規化座標系の大きさ。
public struct NormalizedSize: Hashable, Codable, Sendable {
    public let width: Double
    public let height: Double

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// Vision 正規化座標系の矩形（[0, 1] × [0, 1]、左下原点）。
public struct NormalizedRect: Hashable, Codable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var center: NormalizedPoint {
        NormalizedPoint(x: x + width / 2.0, y: y + height / 2.0)
    }

    public var size: NormalizedSize {
        NormalizedSize(width: width, height: height)
    }

    public var area: Double {
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return 0 }
        return width * height
    }
}

/// 頭の向き（ラジアン）。Vision が値を返さない場合は `nil` として欠損を区別する。
public struct HeadPose: Hashable, Codable, Sendable {
    public let yaw: Double?
    public let pitch: Double?
    public let roll: Double?

    public init(yaw: Double?, pitch: Double?, roll: Double?) {
        self.yaw = HeadPose.sanitize(yaw)
        self.pitch = HeadPose.sanitize(pitch)
        self.roll = HeadPose.sanitize(roll)
    }

    public var isComplete: Bool {
        yaw != nil && pitch != nil && roll != nil
    }

    private static func sanitize(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }
}

/// 片目のランドマークから抽出した瞳位置・開閉指標。
public struct EyeFeature: Hashable, Codable, Sendable {
    /// 目のバウンディングボックスに対する瞳の相対位置（0〜1 が目安）。瞳未検出時は nil。
    public let pupilRelativePosition: NormalizedPoint?
    /// 目の縦横比（Eye Aspect Ratio, EAR）。まばたきや開閉状態の判定に使う。
    public let aspectRatio: Double?

    public init(pupilRelativePosition: NormalizedPoint?, aspectRatio: Double?) {
        self.pupilRelativePosition = pupilRelativePosition
        self.aspectRatio = aspectRatio
    }

    public var isPupilDetected: Bool {
        pupilRelativePosition != nil
    }
}

/// まばたき・品質判定用の補助指標。
public struct FaceFeatureQuality: Hashable, Codable, Sendable {
    public let leftEyeAspectRatio: Double?
    public let rightEyeAspectRatio: Double?
    public let averageEyeAspectRatio: Double?
    public let hasLeftPupil: Bool
    public let hasRightPupil: Bool
    public let isLikelyBlinking: Bool
    public let hasCompleteHeadPose: Bool

    public init(
        leftEyeAspectRatio: Double?,
        rightEyeAspectRatio: Double?,
        averageEyeAspectRatio: Double?,
        hasLeftPupil: Bool,
        hasRightPupil: Bool,
        isLikelyBlinking: Bool,
        hasCompleteHeadPose: Bool
    ) {
        self.leftEyeAspectRatio = leftEyeAspectRatio
        self.rightEyeAspectRatio = rightEyeAspectRatio
        self.averageEyeAspectRatio = averageEyeAspectRatio
        self.hasLeftPupil = hasLeftPupil
        self.hasRightPupil = hasRightPupil
        self.isLikelyBlinking = isLikelyBlinking
        self.hasCompleteHeadPose = hasCompleteHeadPose
    }
}

/// 1フレームから抽出した顔・頭・瞳の特徴量。映像や画像は一切保持しない。
public struct FaceFeatureSample: Hashable, Codable, Sendable {
    /// フレームのタイムスタンプ（秒、単調増加時刻）。
    public let timestamp: TimeInterval
    /// 顔検出の信頼度（0.0〜1.0）。
    public let confidence: Double
    /// 頭の向き（yaw / pitch / roll、ラジアン）。
    public let headPose: HeadPose
    /// 画像全体に対する顔バウンディングボックス（正規化座標）。
    public let boundingBox: NormalizedRect
    /// 左目の特徴量。
    public let leftEye: EyeFeature?
    /// 右目の特徴量。
    public let rightEye: EyeFeature?
    /// まばたき・品質判定用の補助指標。
    public let quality: FaceFeatureQuality

    public init(
        timestamp: TimeInterval,
        confidence: Double,
        headPose: HeadPose,
        boundingBox: NormalizedRect,
        leftEye: EyeFeature?,
        rightEye: EyeFeature?,
        quality: FaceFeatureQuality
    ) {
        self.timestamp = timestamp
        self.confidence = confidence
        self.headPose = headPose
        self.boundingBox = boundingBox
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.quality = quality
    }

    public var faceCenter: NormalizedPoint {
        boundingBox.center
    }

    public var faceSize: NormalizedSize {
        boundingBox.size
    }

    public var faceArea: Double {
        boundingBox.area
    }
}

/// ランドマーク点群と検出結果から `FaceFeatureSample` を組み立てる純粋計算。
public enum FaceFeatureExtractor {
    public static let defaultBlinkEARThreshold: Double = 0.15
    private static let minimumDimension: Double = 1e-6

    /// - Parameters:
    ///   - imageSize: 解析した画像の向き補正後の画素寸法。
    ///   - leftEyePoints: 目と瞳の点群は、いずれも顔バウンディングボックス基準の正規化座標。
    public static func makeSample(
        timestamp: TimeInterval,
        confidence: Double,
        boundingBox: NormalizedRect,
        imageSize: CGSize,
        yaw: Double?,
        pitch: Double?,
        roll: Double?,
        leftEyePoints: [NormalizedPoint],
        leftPupilPoints: [NormalizedPoint],
        rightEyePoints: [NormalizedPoint],
        rightPupilPoints: [NormalizedPoint],
        blinkEARThreshold: Double = defaultBlinkEARThreshold
    ) -> FaceFeatureSample {
        let headPose = HeadPose(yaw: yaw, pitch: pitch, roll: roll)
        let verticalScale = pixelAspectScale(boundingBox: boundingBox, imageSize: imageSize)
        let leftEye = eyeFeature(
            eyePoints: leftEyePoints,
            pupilPoints: leftPupilPoints,
            verticalScale: verticalScale
        )
        let rightEye = eyeFeature(
            eyePoints: rightEyePoints,
            pupilPoints: rightPupilPoints,
            verticalScale: verticalScale
        )

        let leftEAR = leftEye?.aspectRatio
        let rightEAR = rightEye?.aspectRatio
        let averageEAR: Double?
        switch (leftEAR, rightEAR) {
        case let (l?, r?):
            averageEAR = (l + r) / 2.0
        case let (l?, nil):
            averageEAR = l
        case let (nil, r?):
            averageEAR = r
        case (nil, nil):
            averageEAR = nil
        }

        let isLikelyBlinking = averageEAR.map { $0 < blinkEARThreshold } ?? false
        let quality = FaceFeatureQuality(
            leftEyeAspectRatio: leftEAR,
            rightEyeAspectRatio: rightEAR,
            averageEyeAspectRatio: averageEAR,
            hasLeftPupil: leftEye?.isPupilDetected ?? false,
            hasRightPupil: rightEye?.isPupilDetected ?? false,
            isLikelyBlinking: isLikelyBlinking,
            hasCompleteHeadPose: headPose.isComplete
        )

        return FaceFeatureSample(
            timestamp: timestamp,
            confidence: confidence,
            headPose: headPose,
            boundingBox: boundingBox,
            leftEye: leftEye,
            rightEye: rightEye,
            quality: quality
        )
    }

    /// 顔ボックス基準の座標で、x の単位に対する y の単位の画素長の比。
    private static func pixelAspectScale(boundingBox: NormalizedRect, imageSize: CGSize) -> Double {
        let pixelWidth = boundingBox.width * Double(imageSize.width)
        let pixelHeight = boundingBox.height * Double(imageSize.height)
        let scale = pixelHeight / pixelWidth
        return scale.isFinite && scale > 0 ? scale : 1.0
    }

    /// 目の輪郭点群と瞳点群から、瞳の相対位置および EAR を計算する。
    ///
    /// `verticalScale` は y 座標を x 座標と同じ画素単位にそろえる倍率で、EAR の計算に使う。
    public static func eyeFeature(
        eyePoints: [NormalizedPoint],
        pupilPoints: [NormalizedPoint],
        verticalScale: Double = 1.0
    ) -> EyeFeature? {
        guard !eyePoints.isEmpty else { return nil }

        let bounds = boundingBox(of: eyePoints)
        // 瞳の相対位置は軸ごとに正規化するため、倍率の適用は EAR だけでよい。
        let ear = eyeAspectRatio(
            eyePoints: eyePoints.map { NormalizedPoint(x: $0.x, y: $0.y * verticalScale) }
        )
        let relativePupil = relativePupilPosition(pupilPoints: pupilPoints, eyeBounds: bounds)

        if ear == nil && relativePupil == nil {
            return nil
        }
        return EyeFeature(pupilRelativePosition: relativePupil, aspectRatio: ear)
    }

    /// 目の縦横比（EAR）を計算する。
    ///
    /// Vision の 76 点コンステレーション（6 点輪郭、p0/p3 が目尻・目頭）の場合は
    /// 標準 6 点 EAR `(d(p1,p5) + d(p2,p4)) / (2 * d(p0,p3))` を使い、
    /// 点数や頂点順が異なる場合はバウンディングボックス比 `height / width` にフォールバックする。
    public static func eyeAspectRatio(eyePoints: [NormalizedPoint]) -> Double? {
        guard !eyePoints.isEmpty else { return nil }
        return eyeAspectRatio(eyePoints: eyePoints, bounds: boundingBox(of: eyePoints))
    }

    private static func eyeAspectRatio(
        eyePoints: [NormalizedPoint],
        bounds: NormalizedRect
    ) -> Double? {
        guard bounds.width > minimumDimension else { return nil }

        if eyePoints.count == 6 {
            let horizontal = distance(eyePoints[0], eyePoints[3])
            let horizontalSpan = abs(eyePoints[0].x - eyePoints[3].x)
            if horizontal > minimumDimension && horizontalSpan >= bounds.width * 0.8 {
                let verticalA = distance(eyePoints[1], eyePoints[5])
                let verticalB = distance(eyePoints[2], eyePoints[4])
                return (verticalA + verticalB) / (2.0 * horizontal)
            }
        }

        return bounds.height / bounds.width
    }

    private static func relativePupilPosition(
        pupilPoints: [NormalizedPoint],
        eyeBounds: NormalizedRect
    ) -> NormalizedPoint? {
        guard !pupilPoints.isEmpty,
              eyeBounds.width > minimumDimension,
              eyeBounds.height > minimumDimension else {
            return nil
        }

        let meanX = pupilPoints.reduce(0.0) { $0 + $1.x } / Double(pupilPoints.count)
        let meanY = pupilPoints.reduce(0.0) { $0 + $1.y } / Double(pupilPoints.count)
        guard meanX.isFinite, meanY.isFinite else { return nil }

        let rx = (meanX - eyeBounds.x) / eyeBounds.width
        let ry = (meanY - eyeBounds.y) / eyeBounds.height
        guard rx.isFinite, ry.isFinite else { return nil }

        return NormalizedPoint(x: rx, y: ry)
    }

    private static func boundingBox(of points: [NormalizedPoint]) -> NormalizedRect {
        var minX = Double.infinity
        var maxX = -Double.infinity
        var minY = Double.infinity
        var maxY = -Double.infinity

        for point in points where point.x.isFinite && point.y.isFinite {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }

        guard minX.isFinite, maxX.isFinite, minY.isFinite, maxY.isFinite else {
            return NormalizedRect(x: 0, y: 0, width: 0, height: 0)
        }
        return NormalizedRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func distance(_ a: NormalizedPoint, _ b: NormalizedPoint) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }
}
