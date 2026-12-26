import Foundation
import XCTest
@testable import KokokamoCore

final class CalibrationCollectionStateMachineTests: XCTestCase {
    private let display = DisplayInfo(
        uuid: "DISPLAY-1",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2,
        isMain: true
    )

    private func makeTargets(count: Int = 3) -> [CalibrationTargetPoint] {
        (0..<count).map { index in
            CalibrationTargetPoint(
                displayUUID: display.uuid,
                displayIndex: 0,
                displayCount: 1,
                pointIndexInDisplay: index,
                pointsPerDisplay: count,
                overallIndex: index,
                totalPoints: count,
                gridPosition: CalibrationGridPosition(row: index / 3, column: index % 3),
                point: QuartzPoint(x: 200.0 + Double(index) * 400.0, y: 450.0)
            )
        }
    }

    private func makeSample(
        timestamp: TimeInterval,
        yaw: Double? = 0.10,
        pitch: Double? = -0.05,
        roll: Double? = 0.01,
        faceCenter: NormalizedPoint = NormalizedPoint(x: 0.50, y: 0.50),
        faceSize: NormalizedSize = NormalizedSize(width: 0.30, height: 0.35),
        leftPupil: NormalizedPoint? = NormalizedPoint(x: 0.50, y: 0.50),
        rightPupil: NormalizedPoint? = NormalizedPoint(x: 0.50, y: 0.50),
        ear: Double? = 0.30,
        confidence: Double = 0.95,
        isLikelyBlinking: Bool = false
    ) -> FaceFeatureSample {
        let headPose = HeadPose(yaw: yaw, pitch: pitch, roll: roll)
        let box = NormalizedRect(
            x: faceCenter.x - faceSize.width / 2.0,
            y: faceCenter.y - faceSize.height / 2.0,
            width: faceSize.width,
            height: faceSize.height
        )
        let leftEye = (leftPupil != nil || ear != nil)
            ? EyeFeature(pupilRelativePosition: leftPupil, aspectRatio: ear)
            : nil
        let rightEye = (rightPupil != nil || ear != nil)
            ? EyeFeature(pupilRelativePosition: rightPupil, aspectRatio: ear)
            : nil
        let quality = FaceFeatureQuality(
            leftEyeAspectRatio: ear,
            rightEyeAspectRatio: ear,
            averageEyeAspectRatio: ear,
            hasLeftPupil: leftPupil != nil,
            hasRightPupil: rightPupil != nil,
            isLikelyBlinking: isLikelyBlinking,
            hasCompleteHeadPose: headPose.isComplete
        )
        return FaceFeatureSample(
            timestamp: timestamp,
            confidence: confidence,
            headPose: headPose,
            boundingBox: box,
            leftEye: leftEye,
            rightEye: rightEye,
            quality: quality
        )
    }

    func testSaccadeWaitFramesAreStrictlyDiscardedBeforeStabilityCollection() {
        let config = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.5,
            pointTimeout: 4.0,
            requiredStableSamples: 5
        )
        let targets = makeTargets(count: 2)
        var machine = CalibrationCollectionStateMachine(targets: targets, configuration: config)
        machine.start(at: 10.0)

        // サッカード待ち期間（10.0 <= t < 10.5）に極端な値の安定フレームを多数入力しても破棄される。
        for i in 0..<8 {
            let t = 10.0 + Double(i) * 0.06 // 10.00 ... 10.42
            let update = machine.ingest(sample: makeSample(timestamp: t, yaw: 0.90), at: t)
            XCTAssertNil(update.finalizedPoint)
            if case .active(let target, .waitingSaccade(let progress)) = update.state {
                XCTAssertEqual(target, targets[0])
                XCTAssertGreaterThanOrEqual(progress, 0.0)
                XCTAssertLessThan(progress, 1.0)
            } else {
                XCTFail("Expected waitingSaccade, got \(update.state)")
            }
        }

        // 10.5 以降の安定フレーム 5 枚で初めて自動確定する。
        var finalized: CalibrationPointOutcome?
        for i in 0..<5 {
            let t = 10.50 + Double(i) * 0.07
            let update = machine.ingest(sample: makeSample(timestamp: t, yaw: 0.12), at: t)
            if i < 4 {
                XCTAssertNil(update.finalizedPoint)
            } else {
                finalized = update.finalizedPoint
            }
        }

        guard let finalized else {
            XCTFail("Expected point 0 to finalize after 5 post-saccade stable frames")
            return
        }
        XCTAssertEqual(finalized.resolution, .autoStable(frameCount: 5))
        XCTAssertEqual(finalized.sample?.sample.headPose.yaw ?? -1, 0.12, accuracy: 1e-9)

        // 自動的に次点（target[1]）のサッカード待ちへ進行している。
        if case .active(let nextTarget, .waitingSaccade) = machine.state {
            XCTAssertEqual(nextTarget, targets[1])
        } else {
            XCTFail("Expected active waitingSaccade on target 1, got \(machine.state)")
        }
    }

    func testStabilityDetectionBlocksWhileHeadOrPupilMovesAndFinalizesOnceSettled() {
        let config = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.4,
            pointTimeout: 4.5,
            requiredStableSamples: 5,
            maxHeadAngleVariation: 0.03,
            maxPupilPositionVariation: 0.06
        )
        var machine = CalibrationCollectionStateMachine(
            targets: makeTargets(count: 1),
            configuration: config
        )
        machine.start(at: 0.0)

        // 1) 頭が動き続けている間は確定しない
        for i in 0..<6 {
            let t = 0.5 + Double(i) * 0.07
            let update = machine.ingest(
                sample: makeSample(timestamp: t, yaw: Double(i) * 0.08),
                at: t
            )
            XCTAssertNil(update.finalizedPoint)
        }

        // 2) 頭は止まっているが瞳が大きく動いている間も確定しない
        for i in 0..<5 {
            let t = 1.0 + Double(i) * 0.07
            let pupilX = i.isMultiple(of: 2) ? 0.25 : 0.75
            let update = machine.ingest(
                sample: makeSample(
                    timestamp: t,
                    yaw: 0.20,
                    leftPupil: NormalizedPoint(x: pupilX, y: 0.5),
                    rightPupil: NormalizedPoint(x: pupilX, y: 0.5)
                ),
                at: t
            )
            XCTAssertNil(update.finalizedPoint)
        }

        // 3) 頭・顔・瞳がすべて閾値内に落ち着いたら 5 フレームで自動完了する
        var finalUpdate = CalibrationCollectionUpdate(state: machine.state)
        for i in 0..<5 {
            let t = 1.5 + Double(i) * 0.07
            let jitter = Double(i - 2) * 0.002
            finalUpdate = machine.ingest(
                sample: makeSample(
                    timestamp: t,
                    yaw: 0.20 + jitter,
                    pitch: -0.10 + jitter,
                    leftPupil: NormalizedPoint(x: 0.52 + jitter, y: 0.48),
                    rightPupil: NormalizedPoint(x: 0.52 + jitter, y: 0.48)
                ),
                at: t
            )
        }

        XCTAssertEqual(finalUpdate.finalizedPoint?.resolution, .autoStable(frameCount: 5))
        if case .completed(let result) = finalUpdate.state {
            XCTAssertEqual(result.collectedCount, 1)
            XCTAssertEqual(result.skippedCount, 0)
        } else {
            XCTFail("Expected completed state, got \(finalUpdate.state)")
        }
    }

    func testExcludesBlinkingNoFaceLowConfidenceIncompletePoseAndSingleFrameBlurAndComputesMedian() {
        let config = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.5,
            pointTimeout: 4.0,
            requiredStableSamples: 5,
            minimumConfidence: 0.6,
            maxHeadAngleVariation: 0.04
        )
        var machine = CalibrationCollectionStateMachine(
            targets: makeTargets(count: 1),
            configuration: config
        )
        machine.start(at: 0.0)

        // 有効フレーム 1, 2（yaw = 0.09, 0.11）
        _ = machine.ingest(
            sample: makeSample(
                timestamp: 0.50,
                yaw: 0.09,
                pitch: -0.04,
                faceCenter: NormalizedPoint(x: 0.49, y: 0.51),
                leftPupil: NormalizedPoint(x: 0.48, y: 0.50),
                rightPupil: NormalizedPoint(x: 0.50, y: 0.52)
            ),
            at: 0.50
        )
        _ = machine.ingest(
            sample: makeSample(
                timestamp: 0.57,
                yaw: 0.11,
                pitch: -0.06,
                faceCenter: NormalizedPoint(x: 0.51, y: 0.49),
                leftPupil: NormalizedPoint(x: 0.52, y: 0.50),
                rightPupil: NormalizedPoint(x: 0.52, y: 0.50)
            ),
            at: 0.57
        )

        // 顔未検出フレーム（除外され、フェーズに isFaceDetected: false が反映）
        let noFaceUpdate = machine.ingest(sample: nil, at: 0.64)
        XCTAssertEqual(
            noFaceUpdate.state,
            .active(
                target: machine.targets[0],
                phase: .collecting(collectedFrames: 2, requiredFrames: 5, isFaceDetected: false, isBlinking: false)
            )
        )

        // まばたきフレーム（極端な yaw でも除外され、安定ウィンドウも壊さない）
        let blinkUpdate = machine.ingest(
            sample: makeSample(timestamp: 0.71, yaw: 0.99, ear: 0.08, isLikelyBlinking: true),
            at: 0.71
        )
        XCTAssertEqual(
            blinkUpdate.state,
            .active(
                target: machine.targets[0],
                phase: .collecting(collectedFrames: 2, requiredFrames: 5, isFaceDetected: true, isBlinking: true)
            )
        )

        // 頭姿勢欠損・低信頼度フレームも除外される
        _ = machine.ingest(sample: makeSample(timestamp: 0.78, yaw: 0.99, pitch: nil), at: 0.78)
        _ = machine.ingest(sample: makeSample(timestamp: 0.85, yaw: 0.99, confidence: 0.2), at: 0.85)

        // 単発ブレ（外れ値スパイク）も安定クラスタを壊さず除外される
        let blurUpdate = machine.ingest(
            sample: makeSample(timestamp: 0.92, yaw: 0.65, pitch: 0.40),
            at: 0.92
        )
        XCTAssertEqual(
            blurUpdate.state,
            .active(
                target: machine.targets[0],
                phase: .collecting(collectedFrames: 2, requiredFrames: 5, isFaceDetected: true, isBlinking: false)
            )
        )

        // 残り 3 枚の正常フレーム（yaw = 0.10, 0.105, 0.095）→ ソート順 [0.09, 0.095, 0.10, 0.105, 0.11] の中央値 0.10
        _ = machine.ingest(
            sample: makeSample(
                timestamp: 0.99,
                yaw: 0.10,
                pitch: -0.05,
                faceCenter: NormalizedPoint(x: 0.50, y: 0.50),
                leftPupil: NormalizedPoint(x: 0.50, y: 0.50),
                rightPupil: NormalizedPoint(x: 0.51, y: 0.51)
            ),
            at: 0.99
        )
        _ = machine.ingest(
            sample: makeSample(
                timestamp: 1.06,
                yaw: 0.105,
                pitch: -0.055,
                faceCenter: NormalizedPoint(x: 0.505, y: 0.505),
                leftPupil: NormalizedPoint(x: 0.51, y: 0.51),
                rightPupil: NormalizedPoint(x: 0.53, y: 0.53)
            ),
            at: 1.06
        )
        let done = machine.ingest(
            sample: makeSample(
                timestamp: 1.13,
                yaw: 0.095,
                pitch: -0.045,
                faceCenter: NormalizedPoint(x: 0.495, y: 0.495),
                leftPupil: NormalizedPoint(x: 0.49, y: 0.49),
                rightPupil: NormalizedPoint(x: 0.49, y: 0.49)
            ),
            at: 1.13
        )

        guard let rep = done.finalizedPoint?.sample?.sample else {
            XCTFail("Expected finalized representative sample")
            return
        }
        XCTAssertEqual(done.finalizedPoint?.resolution, .autoStable(frameCount: 5))
        XCTAssertEqual(rep.headPose.yaw ?? -1, 0.10, accuracy: 1e-9)
        XCTAssertEqual(rep.headPose.pitch ?? -1, -0.05, accuracy: 1e-9)
        XCTAssertEqual(rep.faceCenter.x, 0.50, accuracy: 1e-9)
        XCTAssertEqual(rep.faceCenter.y, 0.50, accuracy: 1e-9)
        XCTAssertEqual(rep.leftEye?.pupilRelativePosition?.x ?? -1, 0.50, accuracy: 1e-9)
        XCTAssertEqual(rep.rightEye?.pupilRelativePosition?.x ?? -1, 0.51, accuracy: 1e-9)
        XCTAssertFalse(rep.quality.isLikelyBlinking)
    }

    func testPointTimeoutResolvesWithRobustMedianOrSkipsWithoutHanging() {
        let config = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.5,
            pointTimeout: 3.0,
            requiredStableSamples: 8,
            maxHeadAngleVariation: 0.02
        )
        let targets = makeTargets(count: 3)
        var machine = CalibrationCollectionStateMachine(targets: targets, configuration: config)
        machine.start(at: 0.0)

        // 点 0: 安定規定数に達しないまま数フレーム＋外れ値が入った状態でタイムアウト → MAD フィルタ＋中央値で確定
        _ = machine.ingest(sample: makeSample(timestamp: 0.6, yaw: 0.10), at: 0.6)
        _ = machine.ingest(sample: makeSample(timestamp: 0.8, yaw: 0.105), at: 0.8)
        _ = machine.ingest(sample: makeSample(timestamp: 1.0, yaw: 0.095), at: 1.0)
        _ = machine.ingest(sample: makeSample(timestamp: 1.2, yaw: 0.85), at: 1.2) // 大きなブレ
        let timeout0 = machine.tick(at: 3.0)

        XCTAssertEqual(timeout0.finalizedPoint?.target, targets[0])
        if case .timedOutFallback(let count) = timeout0.finalizedPoint?.resolution {
            XCTAssertEqual(count, 3) // 外れ値 0.85 が除外された 3 件で中央値算出
        } else {
            XCTFail("Expected timedOutFallback, got \(String(describing: timeout0.finalizedPoint?.resolution))")
        }
        XCTAssertEqual(timeout0.finalizedPoint?.sample?.sample.headPose.yaw ?? -1, 0.10, accuracy: 1e-9)

        // 点 1: サッカード期間内だけフレームがあり、サッカード後は顔未検出のままタイムアウト → サッカードフレームを使わずスキップ
        _ = machine.ingest(sample: makeSample(timestamp: 3.2, yaw: 0.50), at: 3.2)
        let timeout1 = machine.tick(at: 6.0)
        XCTAssertEqual(timeout1.finalizedPoint?.target, targets[1])
        XCTAssertNil(timeout1.finalizedPoint?.sample)
        XCTAssertEqual(timeout1.finalizedPoint?.resolution, .skipped(.timeoutWithoutValidSamples))

        // 点 2: フレーム一切なしでも tick のみでタイムアウトしセッションが完了する（ハングしない）
        let timeout2 = machine.tick(at: 9.0)
        XCTAssertEqual(timeout2.finalizedPoint?.target, targets[2])
        XCTAssertEqual(timeout2.finalizedPoint?.resolution, .skipped(.timeoutWithoutValidSamples))
        if case .completed(let result) = timeout2.state {
            XCTAssertEqual(result.totalTargetCount, 3)
            XCTAssertEqual(result.collectedCount, 1)
            XCTAssertEqual(result.skippedCount, 2)
        } else {
            XCTFail("Expected completed state after final timeout")
        }
    }

    func testManualConfirmSpaceAdvancesWithMedianOrSkipsWhenNoValidSample() {
        let config = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.5,
            pointTimeout: 4.0,
            requiredStableSamples: 8
        )
        let targets = makeTargets(count: 2)
        var machine = CalibrationCollectionStateMachine(targets: targets, configuration: config)
        machine.start(at: 0.0)

        // 点 0: 3 フレームだけ溜まった状態で Space 手動確定 → 規定 8 フレーム未満でも即時確定して次点へ
        _ = machine.ingest(sample: makeSample(timestamp: 0.6, yaw: 0.19), at: 0.6)
        _ = machine.ingest(sample: makeSample(timestamp: 0.7, yaw: 0.20), at: 0.7)
        _ = machine.ingest(sample: makeSample(timestamp: 0.8, yaw: 0.21), at: 0.8)
        let confirm0 = machine.confirmCurrentPoint(at: 0.85)

        XCTAssertEqual(confirm0.finalizedPoint?.resolution, .manualConfirmed(frameCount: 3))
        XCTAssertEqual(confirm0.finalizedPoint?.sample?.sample.headPose.yaw ?? -1, 0.20, accuracy: 1e-9)

        // 点 1: 有効フレームなしで Space 手動確定 → スキップして完了
        let confirm1 = machine.confirmCurrentPoint(at: 1.0)
        XCTAssertEqual(confirm1.finalizedPoint?.resolution, .skipped(.manualConfirmWithoutValidSamples))
        XCTAssertNil(confirm1.finalizedPoint?.sample)
        if case .completed(let result) = confirm1.state {
            XCTAssertEqual(result.collectedCount, 1)
            XCTAssertEqual(result.skippedCount, 1)
        } else {
            XCTFail("Expected completed state")
        }
    }

    func testManualConfirmNeverUsesSaccadeWaitFrames() {
        var machine = CalibrationCollectionStateMachine(targets: makeTargets(count: 1))
        machine.start(at: 0.0)

        _ = machine.ingest(sample: makeSample(timestamp: 0.1), at: 0.1)
        let confirm = machine.confirmCurrentPoint(at: 0.2)

        XCTAssertEqual(confirm.finalizedPoint?.resolution, .skipped(.manualConfirmWithoutValidSamples))
        XCTAssertNil(confirm.finalizedPoint?.sample)
    }

    func testDelayedFramesAreJudgedByCaptureTimeAndNextPointStartsAtProcessingTime() {
        let config = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.5,
            pointTimeout: 4.0,
            requiredStableSamples: 1
        )
        var machine = CalibrationCollectionStateMachine(targets: makeTargets(count: 2), configuration: config)
        machine.start(at: 0.0)

        // 0.4 秒で撮影され 0.6 秒に届いたフレームはサッカード待ちとして破棄する。
        let delayed = machine.ingest(sample: makeSample(timestamp: 0.4), at: 0.4, now: 0.6)
        XCTAssertNil(delayed.finalizedPoint)

        let done = machine.ingest(sample: makeSample(timestamp: 0.7), at: 0.7, now: 0.9)
        XCTAssertNotNil(done.finalizedPoint)

        // 次点は処理時刻 0.9 に始まるため、1.3 秒の撮影はまだサッカード待ち。
        let early = machine.ingest(sample: makeSample(timestamp: 1.3), at: 1.3, now: 1.5)
        XCTAssertNil(early.finalizedPoint)
    }

    func testCancelEscTerminatesSessionImmediatelyAndIgnoresSubsequentEvents() {
        var machine = CalibrationCollectionStateMachine(targets: makeTargets(count: 2))
        machine.start(at: 0.0)

        let cancelled = machine.cancel()
        XCTAssertEqual(cancelled.state, .cancelled)
        XCTAssertNil(cancelled.finalizedPoint)

        // キャンセル後の入力・tick・手動確定はすべて無視される
        XCTAssertEqual(machine.ingest(sample: makeSample(timestamp: 1.0), at: 1.0).state, .cancelled)
        XCTAssertEqual(machine.tick(at: 10.0).state, .cancelled)
        XCTAssertEqual(machine.confirmCurrentPoint(at: 10.0).state, .cancelled)
        XCTAssertTrue(machine.outcomes.isEmpty)
    }

    func testStaleTimestampFramesFromPreviousPointAreIgnored() {
        let config = CalibrationCollectionConfiguration(
            saccadeWaitDuration: 0.0,
            pointTimeout: 4.0,
            requiredStableSamples: 2
        )
        let targets = makeTargets(count: 2)
        var machine = CalibrationCollectionStateMachine(targets: targets, configuration: config)
        machine.start(at: 1.0)

        _ = machine.ingest(sample: makeSample(timestamp: 1.1, yaw: 0.1), at: 1.1)
        let done0 = machine.ingest(sample: makeSample(timestamp: 1.2, yaw: 0.1), at: 1.2)
        XCTAssertEqual(done0.finalizedPoint?.target, targets[0])

        // 点 1 の開始時刻 1.2 より古い遅延フレーム（1.15）は完全に無視される
        let staleUpdate = machine.ingest(sample: makeSample(timestamp: 1.15, yaw: 0.99), at: 1.15)
        XCTAssertEqual(
            staleUpdate.state,
            .active(
                target: targets[1],
                phase: .collecting(collectedFrames: 0, requiredFrames: 2, isFaceDetected: false, isBlinking: false)
            )
        )
    }
}
