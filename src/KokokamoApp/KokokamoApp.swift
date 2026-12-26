import AppKit
import KokokamoCore

@main
enum KokokamoApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Dock に出さずメニューバーに常駐する（LSUIElement 相当）。
        app.setActivationPolicy(.accessory)
        // NSApplication.delegate は弱参照のため、実行中は保持する。
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var statusMenuItem: NSMenuItem?
    private var calibrateMenuItem: NSMenuItem?

    private let calibrationStore = JSONCalibrationStore.makeDefault()
    private lazy var capturePipeline = FaceCapturePipeline.makeSystemDefault()
    private lazy var calibrationCoordinator = CalibrationSessionCoordinator.makeSystemDefault(
        store: calibrationStore
    )
    private var pendingCalibrationStart = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        configurePipelineAndCalibration()
        setupStatusMenu()
    }

    func applicationWillTerminate(_ notification: Notification) {
        pendingCalibrationStart = false
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
        }
        capturePipeline.stop()
    }

    private func configurePipelineAndCalibration() {
        capturePipeline.onTrackingStateChange = { [weak self] trackingState in
            guard let self, self.calibrationCoordinator.isRunning else { return }
            self.calibrationCoordinator.ingest(trackingState: trackingState)
        }

        capturePipeline.onPipelineStateChange = { [weak self] pipelineState in
            self?.handlePipelineStateChange(pipelineState)
        }

        calibrationCoordinator.onCompletion = { [weak self] outcome in
            self?.handleCalibrationCompletion(outcome)
        }
    }

    private func setupStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "ここかも"

        let menu = NSMenu()

        let status = NSMenuItem(title: "状態: 待機中", action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        statusMenuItem = status

        menu.addItem(.separator())

        let calibrate = NSMenuItem(
            title: "9点キャリブレーションを開始",
            action: #selector(toggleCalibration),
            keyEquivalent: ""
        )
        calibrate.target = self
        menu.addItem(calibrate)
        calibrateMenuItem = calibrate

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "終了",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quit.target = NSApp
        menu.addItem(quit)

        item.menu = menu
        statusItem = item
    }

    @objc private func toggleCalibration() {
        if calibrationCoordinator.isRunning {
            calibrationCoordinator.cancel()
            return
        }

        if let camera = capturePipeline.pipelineState.activeCamera {
            beginCalibration(with: camera)
            return
        }

        pendingCalibrationStart = true
        updateStatus("カメラを起動中…")
        if capturePipeline.pipelineState == .pausedByUser {
            capturePipeline.resume()
            return
        }
        Task { [weak self] in
            await self?.capturePipeline.startWithPermissionRequest()
        }
    }

    private func beginCalibration(with camera: CameraDeviceInfo) {
        pendingCalibrationStart = false
        calibrateMenuItem?.title = "キャリブレーションをキャンセル"
        updateStatus("キャリブレーション中（\(camera.localizedName)）")
        calibrationCoordinator.start(cameraID: camera.id)
    }

    private func handlePipelineStateChange(_ state: CapturePipelineState) {
        if pendingCalibrationStart {
            switch state {
            case .running(let camera):
                beginCalibration(with: camera)
            case .unauthorized:
                abortPendingCalibration("カメラ権限が許可されていません")
            case .noCamera:
                abortPendingCalibration("利用可能なカメラが見つかりません")
            case .failed(let message):
                abortPendingCalibration("カメラ起動エラー: \(message)")
            case .pausedByUser:
                capturePipeline.resume()
            case .suspended:
                abortPendingCalibration("スリープまたは画面ロック中のため開始できません")
            case .stopped:
                break
            }
            return
        }

        if calibrationCoordinator.isRunning {
            calibrationCoordinator.handle(pipelineState: state)
            if !calibrationCoordinator.isRunning {
                updateStatus("カメラが停止または切り替わったため中止しました")
            }
        }
    }

    /// 開始待ちを取り消す。後からカメラが勝手に起動しないようパイプラインも止める。
    private func abortPendingCalibration(_ message: String) {
        pendingCalibrationStart = false
        capturePipeline.stop()
        updateStatus(message)
    }

    private func handleCalibrationCompletion(_ outcome: CalibrationSessionOutcome) {
        calibrateMenuItem?.title = "9点キャリブレーションを開始"
        // このアプリでカメラを使うのはキャリブレーション中だけなので、終了したら止める。
        capturePipeline.stop()

        switch outcome {
        case .completed(let result):
            let collected = result.collection.collectedCount
            let total = result.collection.totalTargetCount
            updateStatus("キャリブレーション完了（\(collected)/\(total)点・モデル保存済み）")
        case .cancelled:
            updateStatus("キャリブレーションをキャンセルしました")
        case .failed(let error):
            switch error {
            case .noDisplays:
                updateStatus("失敗: 有効なディスプレイが見つかりません")
            case .displayQueryFailed(let detail):
                updateStatus("失敗: ディスプレイ取得エラー（\(detail)）")
            case .insufficientSamples(let required, let actual):
                updateStatus("失敗: 有効サンプル不足（\(actual)/\(required)点）")
            case .trainingFailed:
                updateStatus("失敗: モデルの学習に失敗しました")
            case .persistenceFailed:
                updateStatus("失敗: モデルの保存に失敗しました")
            }
        }
    }

    private func updateStatus(_ message: String) {
        statusMenuItem?.title = "状態: \(message)"
    }
}
