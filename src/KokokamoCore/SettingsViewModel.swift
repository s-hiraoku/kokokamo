import Combine
import Foundation

/// 設定画面で表示するホットキー種別タブ。
public enum HotkeyKindChoice: String, CaseIterable, Identifiable, Sendable {
    case singleModifier
    case keyCombination
    case functionKey

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .singleModifier:
            return "単押し修飾キー"
        case .keyCombination:
            return "組み合わせキー"
        case .functionKey:
            return "F13〜F19"
        }
    }
}

/// 設定画面に表示する保存済みキャリブレーション 1 件のサマリー。
public struct SavedCalibrationSummary: Identifiable, Equatable, Sendable {
    public var id: CalibrationKey { key }
    public let key: CalibrationKey
    public let cameraDisplayName: String
    public let displaySummary: String
    public let createdAt: Date
    public let modelModeText: String
    public let validationSummary: String?
    public let isActive: Bool

    public init(
        key: CalibrationKey,
        cameraDisplayName: String,
        displaySummary: String,
        createdAt: Date,
        modelModeText: String,
        validationSummary: String?,
        isActive: Bool
    ) {
        self.key = key
        self.cameraDisplayName = cameraDisplayName
        self.displaySummary = displaySummary
        self.createdAt = createdAt
        self.modelModeText = modelModeText
        self.validationSummary = validationSummary
        self.isActive = isActive
    }
}

/// 設定画面（SwiftUI）と `GazePrototypeController`・`LoginItemManaging` を接続する ViewModel。
///
/// - バリデーションエラー時は不正な設定を保存せず、理由を分かりやすく公開する。
/// - 有効な変更は即座に永続化し、ホットキー・カメラ・候補表示・視線オーバーレイへ反映する。
/// - 権限不足の状態でもすべての閲覧・設定変更・削除・ログイン時起動トグルが行える。
@MainActor
public final class SettingsViewModel: ObservableObject {
    // MARK: - Persisted & Live State

    @Published public private(set) var settings: AppSettings
    @Published public private(set) var statusSnapshot: PrototypeStatusSnapshot
    @Published public private(set) var permissionSnapshot: PermissionSnapshot
    @Published public private(set) var permissionState: PermissionOverallState

    // MARK: - Hotkey State

    @Published public var hotkeyKind: HotkeyKindChoice
    @Published public var selectedSingleModifier: ModifierKey
    @Published public var selectedFunctionKey: FunctionKey
    @Published public var combinationModifiers: ModifierFlags
    @Published public var combinationKeyCode: PhysicalKeyCode
    @Published public private(set) var isRecordingHotkey: Bool = false
    @Published public private(set) var recordingActiveModifiers: ModifierFlags = []
    @Published public private(set) var hotkeyErrorMessage: String?

    // MARK: - Camera State

    @Published public private(set) var availableCameras: [CameraDeviceInfo] = []
    @Published public private(set) var selectedCamera: CameraDeviceInfo?
    @Published public private(set) var cameraFallbackNotice: String?
    @Published public var preferredCameraUniqueID: String

    // MARK: - Candidate & Label Draft State

    @Published public var draftMaxCandidatesPerPage: Int
    @Published public var draftSearchRadiusScale: Double
    @Published public var draftLabelInput: String
    @Published public private(set) var parsedLabelCount: Int
    @Published public private(set) var candidateValidationErrorMessage: String?
    @Published public private(set) var labelValidationErrorMessage: String?
    @Published public private(set) var hasUnsavedCandidateDraft: Bool = false

    // MARK: - Calibration Management State

    @Published public private(set) var savedCalibrations: [SavedCalibrationSummary] = []
    @Published public private(set) var calibrationErrorMessage: String?
    @Published public private(set) var canStartCalibration: Bool = false
    @Published public private(set) var calibrationDisabledReason: String?
    @Published public private(set) var isCalibrating: Bool = false

    // MARK: - Login Item (`SMAppService`) State

    @Published public private(set) var loginItemStatus: LoginItemRegistrationStatus
    @Published public private(set) var loginItemErrorMessage: String?

    // MARK: - General Persistence Error

    @Published public private(set) var generalErrorMessage: String?

    public var isLaunchAtLoginEnabled: Bool {
        loginItemStatus.isEnabled
    }

    public var onOpenSystemSettings: ((AppPermissionKind) -> Void)?
    public var onOpenOnboarding: (() -> Void)?
    public var onRefreshPermissions: (() -> Void)?

    private let controller: GazePrototypeController
    private let loginItemManager: any LoginItemManaging
    private var hotkeyRecorder = HotkeyRecorderStateMachine()

    public init(
        controller: GazePrototypeController,
        loginItemManager: any LoginItemManaging = SystemLoginItemManager()
    ) {
        self.controller = controller
        self.loginItemManager = loginItemManager

        let initialSettings = controller.settings
        let initialSnapshot = controller.snapshot

        self.settings = initialSettings
        self.statusSnapshot = initialSnapshot
        self.permissionSnapshot = initialSnapshot.permissionSnapshot
        self.permissionState = initialSnapshot.permissionState
        self.availableCameras = initialSnapshot.availableCameras
        self.selectedCamera = initialSnapshot.selectedCamera
        self.preferredCameraUniqueID = initialSettings.preferredCameraID?.uniqueID ?? ""
        self.draftMaxCandidatesPerPage = initialSettings.maxCandidatesPerPage
        self.draftSearchRadiusScale = initialSettings.searchRadiusScale
        self.draftLabelInput = AppSettingsValidator.formatLabelInput(initialSettings.labelCharacters)
        self.parsedLabelCount = initialSettings.labelCharacters.count
        self.loginItemStatus = loginItemManager.currentStatus()

        switch initialSettings.hotkey {
        case .singleModifier(let key):
            self.hotkeyKind = .singleModifier
            self.selectedSingleModifier = key
            self.selectedFunctionKey = .f13
            self.combinationModifiers = [.option]
            self.combinationKeyCode = .space
        case .keyCombination(let combo):
            self.hotkeyKind = .keyCombination
            self.selectedSingleModifier = .rightOption
            self.selectedFunctionKey = .f13
            self.combinationModifiers = combo.modifiers.primaryModifiers
            self.combinationKeyCode = combo.keyCode
        case .functionKey(let fn):
            self.hotkeyKind = .functionKey
            self.selectedSingleModifier = .rightOption
            self.selectedFunctionKey = fn
            self.combinationModifiers = [.option]
            self.combinationKeyCode = .space
        }

        syncFromController(snapshot: initialSnapshot, resetDrafts: true)
    }

    // MARK: - Synchronization

    /// コントローラの最新スナップショットを画面状態へ同期する。
    public func syncFromController(
        snapshot: PrototypeStatusSnapshot,
        resetDrafts: Bool = false
    ) {
        statusSnapshot = snapshot
        permissionSnapshot = snapshot.permissionSnapshot
        permissionState = snapshot.permissionState
        availableCameras = snapshot.availableCameras
        selectedCamera = snapshot.selectedCamera
        settings = snapshot.settings
        isCalibrating = snapshot.activity == .calibrating

        updateCalibrationAvailability(snapshot: snapshot)

        if resetDrafts {
            syncHotkeyDrafts(from: snapshot.settings.hotkey)
            preferredCameraUniqueID = snapshot.settings.preferredCameraID?.uniqueID ?? ""
            draftMaxCandidatesPerPage = snapshot.settings.maxCandidatesPerPage
            draftSearchRadiusScale = snapshot.settings.searchRadiusScale
            draftLabelInput = AppSettingsValidator.formatLabelInput(snapshot.settings.labelCharacters)
            parsedLabelCount = snapshot.settings.labelCharacters.count
            hotkeyErrorMessage = nil
            candidateValidationErrorMessage = nil
            labelValidationErrorMessage = nil
            hasUnsavedCandidateDraft = false
            generalErrorMessage = nil
        } else {
            preferredCameraUniqueID = snapshot.settings.preferredCameraID?.uniqueID ?? ""
            if !isRecordingHotkey && hotkeyErrorMessage == nil {
                syncHotkeyDrafts(from: snapshot.settings.hotkey)
            }
            if !hasUnsavedCandidateDraft {
                draftMaxCandidatesPerPage = snapshot.settings.maxCandidatesPerPage
                draftSearchRadiusScale = snapshot.settings.searchRadiusScale
                draftLabelInput = AppSettingsValidator.formatLabelInput(snapshot.settings.labelCharacters)
                parsedLabelCount = snapshot.settings.labelCharacters.count
            }
        }

        updateCameraFallbackNotice()
        reloadSavedCalibrations()
    }

    /// システム側で変化し得る外部状態（ログイン項目・カメラ一覧・保存済みキャリブレーション）を再取得する。
    public func refreshExternalState() {
        controller.refreshAvailableCameras()
        refreshLoginItemStatus()
        reloadSavedCalibrations()
        updateCameraFallbackNotice()
    }

    // MARK: - Hotkey Actions

    public func selectHotkeyKind(_ kind: HotkeyKindChoice) {
        hotkeyKind = kind
        hotkeyErrorMessage = nil
        switch kind {
        case .singleModifier:
            applyHotkey(.singleModifier(selectedSingleModifier))
        case .functionKey:
            applyHotkey(.functionKey(selectedFunctionKey))
        case .keyCombination:
            let effectiveModifiers = combinationModifiers.primaryModifiers.isEmpty
                ? ModifierFlags.option
                : combinationModifiers.primaryModifiers
            combinationModifiers = effectiveModifiers
            applyHotkey(.keyCombination(KeyCombination(
                keyCode: combinationKeyCode,
                modifiers: effectiveModifiers
            )))
        }
    }

    public func selectSingleModifier(_ key: ModifierKey) {
        hotkeyKind = .singleModifier
        selectedSingleModifier = key
        hotkeyErrorMessage = nil
        applyHotkey(.singleModifier(key))
    }

    public func selectFunctionKey(_ key: FunctionKey) {
        hotkeyKind = .functionKey
        selectedFunctionKey = key
        hotkeyErrorMessage = nil
        applyHotkey(.functionKey(key))
    }

    public func updateKeyCombination(keyCode: PhysicalKeyCode, modifiers: ModifierFlags) {
        hotkeyKind = .keyCombination
        combinationKeyCode = keyCode
        combinationModifiers = modifiers.primaryModifiers

        let combination = KeyCombination(keyCode: keyCode, modifiers: modifiers)
        switch AppSettingsValidator.validateHotkey(.keyCombination(combination)) {
        case .success(let validHotkey):
            hotkeyErrorMessage = nil
            applyHotkey(validHotkey)
        case .failure(let failure):
            hotkeyErrorMessage = failure.errorDescription
        }
    }

    public func beginHotkeyRecording() {
        hotkeyErrorMessage = nil
        recordingActiveModifiers = []
        hotkeyRecorder.beginRecording()
        isRecordingHotkey = true
        controller.setHotkeyRecordingActive(true)
    }

    public func cancelHotkeyRecording() {
        guard isRecordingHotkey || hotkeyRecorder.isRecording else { return }
        hotkeyRecorder.cancelRecording()
        isRecordingHotkey = false
        recordingActiveModifiers = []
        controller.setHotkeyRecordingActive(false)
    }

    @discardableResult
    public func handleRecordedKeyDown(
        keyCode: PhysicalKeyCode,
        modifiers: ModifierFlags
    ) -> Bool {
        guard isRecordingHotkey else { return false }
        let result = hotkeyRecorder.handleKeyDown(keyCode: keyCode, modifiers: modifiers)
        handleHotkeyRecorderResult(result)
        return true
    }

    @discardableResult
    public func handleRecordedFlagsChanged(
        keyCode: PhysicalKeyCode,
        modifiers: ModifierFlags,
        deviceFlags: UInt64 = 0
    ) -> Bool {
        guard isRecordingHotkey else { return false }
        let result = hotkeyRecorder.handleFlagsChanged(
            keyCode: keyCode,
            modifiers: modifiers,
            deviceFlags: deviceFlags
        )
        handleHotkeyRecorderResult(result)
        return true
    }

    public func resetHotkeyToDefault() {
        cancelHotkeyRecording()
        hotkeyErrorMessage = nil
        syncHotkeyDrafts(from: .default)
        applyHotkey(.default)
    }

    // MARK: - Camera Actions

    public func selectPreferredCamera(uniqueID: String) {
        preferredCameraUniqueID = uniqueID
        var updated = settings
        updated.preferredCameraID = uniqueID.isEmpty ? nil : CameraIdentifier(uniqueID: uniqueID)
        commitSettings(updated)
        updateCameraFallbackNotice()
    }

    public func refreshCameras() {
        controller.refreshAvailableCameras()
        availableCameras = controller.pipeline.availableCameras
        selectedCamera = controller.pipeline.selectedCamera
        updateCameraFallbackNotice()
        reloadSavedCalibrations()
    }

    // MARK: - Candidate Limit, Search Range & Label Actions

    public func updateMaxCandidatesPerPage(_ count: Int) {
        draftMaxCandidatesPerPage = count
        validateAndApplyCandidateDraft()
    }

    public func updateSearchRadiusScale(_ scale: Double) {
        let rounded = (scale * 100.0).rounded() / 100.0
        draftSearchRadiusScale = rounded
        let errors = AppSettingsValidator.validateSearchRadiusScale(rounded)
        guard errors.isEmpty else {
            candidateValidationErrorMessage = errors.compactMap(\.errorDescription).joined(separator: "\n")
            return
        }
        var updated = settings
        updated.searchRadiusScale = rounded
        if commitSettings(updated) {
            if AppSettingsValidator.validateMaxCandidatesPerPage(draftMaxCandidatesPerPage).isEmpty {
                candidateValidationErrorMessage = nil
            }
        }
    }

    public func updateLabelInput(_ rawText: String) {
        draftLabelInput = rawText
        parsedLabelCount = AppSettingsValidator.parseLabelInput(rawText).count
        validateAndApplyCandidateDraft()
    }

    public func resetCandidatesAndLabelsToDefault() {
        var updated = settings
        updated.maxCandidatesPerPage = AppSettings.defaultMaxCandidatesPerPage
        updated.searchRadiusScale = AppSettings.defaultSearchRadiusScale
        updated.labelCharacters = AppSettings.defaultLabelCharacters

        if commitSettings(updated) {
            draftMaxCandidatesPerPage = updated.maxCandidatesPerPage
            draftSearchRadiusScale = updated.searchRadiusScale
            draftLabelInput = AppSettingsValidator.formatLabelInput(updated.labelCharacters)
            parsedLabelCount = updated.labelCharacters.count
            candidateValidationErrorMessage = nil
            labelValidationErrorMessage = nil
            hasUnsavedCandidateDraft = false
        }
    }

    // MARK: - Calibration Management Actions

    public func startRecalibration() {
        calibrationErrorMessage = nil
        controller.startCalibration()
    }

    public func deleteCalibration(for key: CalibrationKey) {
        calibrationErrorMessage = nil
        do {
            _ = try controller.deleteSavedCalibration(for: key)
            reloadSavedCalibrations()
        } catch {
            calibrationErrorMessage = "キャリブレーションの削除に失敗しました: \(error.localizedDescription)"
        }
    }

    public func deleteAllCalibrations() {
        calibrationErrorMessage = nil
        do {
            try controller.deleteAllSavedCalibrations()
            reloadSavedCalibrations()
        } catch {
            calibrationErrorMessage = "保存済みキャリブレーションの全削除に失敗しました: \(error.localizedDescription)"
        }
    }

    public func reloadSavedCalibrations() {
        do {
            let records = try controller.savedCalibrationRecords()
            let activeKey = controller.activeRecord?.key
            let camerasByID = Dictionary(uniqueKeysWithValues: availableCameras.map { ($0.id, $0) })

            savedCalibrations = records.map { record in
                let cameraName: String
                if let device = camerasByID[record.key.cameraID] {
                    cameraName = device.localizedName
                } else {
                    cameraName = record.key.cameraID.uniqueID
                }

                let displays = record.key.displayConfiguration.displays
                let resolutions = displays.map { "\($0.width)×\($0.height)" }.joined(separator: ", ")
                let displaySummary = "\(displays.count)画面（\(resolutions)）"

                let mode = record.metadata.modelMode
                let modeText = mode == .headAndPupil ? "瞳補正あり" : "頭のみ"

                let validationSummary: String?
                if let metrics = record.metadata.validationMetrics(for: mode) {
                    validationSummary = String(
                        format: "中央値 %.0fpt / p90 %.0fpt",
                        metrics.medianError,
                        metrics.p90Error
                    )
                } else {
                    validationSummary = nil
                }

                return SavedCalibrationSummary(
                    key: record.key,
                    cameraDisplayName: cameraName,
                    displaySummary: displaySummary,
                    createdAt: record.metadata.createdAt,
                    modelModeText: modeText,
                    validationSummary: validationSummary,
                    isActive: record.key == activeKey
                )
            }
            calibrationErrorMessage = nil
        } catch {
            calibrationErrorMessage = "保存済みキャリブレーションの読み込みに失敗しました: \(error.localizedDescription)"
        }
    }

    // MARK: - Login Item (`SMAppService`) Actions

    public func setLaunchAtLogin(_ enabled: Bool) {
        loginItemErrorMessage = nil
        do {
            if enabled {
                try loginItemManager.register()
            } else {
                try loginItemManager.unregister()
            }
        } catch {
            loginItemErrorMessage = enabled
                ? "ログイン時起動の登録に失敗しました: \(error.localizedDescription)"
                : "ログイン時起動の解除に失敗しました: \(error.localizedDescription)"
        }
        refreshLoginItemStatus()
    }

    public func refreshLoginItemStatus() {
        loginItemStatus = loginItemManager.currentStatus()
    }

    public func openSystemSettingsLoginItems() {
        loginItemManager.openSystemSettingsLoginItems()
    }

    // MARK: - Permission Actions

    public func openSystemSettings(for permission: AppPermissionKind) {
        if let onOpenSystemSettings {
            onOpenSystemSettings(permission)
        } else {
            _ = controller.openSystemSettings(for: permission)
        }
    }

    public func openOnboarding() {
        onOpenOnboarding?()
    }

    public func refreshPermissions() {
        if let onRefreshPermissions {
            onRefreshPermissions()
        } else {
            controller.refreshPermissions()
        }
    }

    // MARK: - Private Helpers

    private func applyHotkey(_ hotkey: Hotkey) {
        var updated = settings
        updated.hotkey = hotkey
        if commitSettings(updated) {
            hotkeyErrorMessage = nil
        }
    }

    private func handleHotkeyRecorderResult(_ result: HotkeyRecorderResult) {
        switch result {
        case .ignored:
            break
        case .inProgress(let activeModifiers):
            recordingActiveModifiers = activeModifiers
        case .recorded(let hotkey):
            isRecordingHotkey = false
            recordingActiveModifiers = []
            controller.setHotkeyRecordingActive(false)
            hotkeyErrorMessage = nil
            syncHotkeyDrafts(from: hotkey)
            applyHotkey(hotkey)
        case .cancelled:
            isRecordingHotkey = false
            recordingActiveModifiers = []
            controller.setHotkeyRecordingActive(false)
        case .rejected(let message):
            hotkeyErrorMessage = message
        }
    }

    private func validateAndApplyCandidateDraft() {
        let tokens = AppSettingsValidator.parseLabelInput(draftLabelInput)
        parsedLabelCount = tokens.count

        let limitErrors = AppSettingsValidator.validateMaxCandidatesPerPage(draftMaxCandidatesPerPage)
        candidateValidationErrorMessage = limitErrors.isEmpty
            ? nil
            : limitErrors.compactMap(\.errorDescription).joined(separator: "\n")

        let labelResult = AppSettingsValidator.validateLabelCharacters(
            tokens,
            maxCandidatesPerPage: limitErrors.isEmpty
                ? draftMaxCandidatesPerPage
                : min(
                    max(draftMaxCandidatesPerPage, AppSettings.minMaxCandidatesPerPage),
                    AppSettings.maxMaxCandidatesPerPage
                )
        )

        switch labelResult {
        case .success(let normalizedLabels):
            labelValidationErrorMessage = nil
            guard limitErrors.isEmpty else {
                hasUnsavedCandidateDraft = true
                return
            }
            var updated = settings
            updated.maxCandidatesPerPage = draftMaxCandidatesPerPage
            updated.labelCharacters = normalizedLabels
            if commitSettings(updated) {
                hasUnsavedCandidateDraft = false
            } else {
                hasUnsavedCandidateDraft = true
            }
        case .failure(let failure):
            labelValidationErrorMessage = failure.errorDescription
            hasUnsavedCandidateDraft = true
        }
    }

    @discardableResult
    private func commitSettings(_ newSettings: AppSettings) -> Bool {
        do {
            try controller.updateSettings(newSettings)
            settings = controller.settings
            generalErrorMessage = nil
            return true
        } catch let error as AppSettingsStoreError {
            generalErrorMessage = error.errorDescription
            return false
        } catch {
            generalErrorMessage = error.localizedDescription
            return false
        }
    }

    private func syncHotkeyDrafts(from hotkey: Hotkey) {
        switch hotkey {
        case .singleModifier(let key):
            hotkeyKind = .singleModifier
            selectedSingleModifier = key
        case .keyCombination(let combo):
            hotkeyKind = .keyCombination
            combinationModifiers = combo.modifiers.primaryModifiers
            combinationKeyCode = combo.keyCode
        case .functionKey(let fn):
            hotkeyKind = .functionKey
            selectedFunctionKey = fn
        }
    }

    private func updateCameraFallbackNotice() {
        let connected = availableCameras.filter(\.isConnected)
        if connected.isEmpty {
            cameraFallbackNotice = "利用可能なカメラが見つかりません。カメラを接続して「一覧を更新」を押してください。"
            return
        }
        if let preferredID = settings.preferredCameraID,
           !connected.contains(where: { $0.id == preferredID })
        {
            if let fallback = selectedCamera {
                cameraFallbackNotice = "選択中のカメラ（\(preferredID.uniqueID)）が未接続のため、現在は「\(fallback.localizedName)」へ自動切替しています。"
            } else {
                cameraFallbackNotice = "選択中のカメラ（\(preferredID.uniqueID)）が未接続です。"
            }
            return
        }
        cameraFallbackNotice = nil
    }

    private func updateCalibrationAvailability(snapshot: PrototypeStatusSnapshot) {
        if snapshot.activity == .calibrating {
            canStartCalibration = false
            calibrationDisabledReason = "キャリブレーションを実行中です。"
            return
        }
        if !snapshot.permissionState.isAllGranted {
            canStartCalibration = false
            calibrationDisabledReason = "カメラ・アクセシビリティ権限を許可するとキャリブレーションを実行できます。"
            return
        }
        if snapshot.availableCameras.filter(\.isConnected).isEmpty {
            canStartCalibration = false
            calibrationDisabledReason = "利用可能なカメラが接続されていません。"
            return
        }
        canStartCalibration = true
        calibrationDisabledReason = nil
    }
}
