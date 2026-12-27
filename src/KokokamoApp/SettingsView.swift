import KokokamoCore
import SwiftUI

/// メニューバー常駐アプリから開く SwiftUI 設定画面。
/// 権限不足の状態でも全項目の閲覧・編集・キャリブレーション管理・ログイン時起動設定を行える。
struct SettingsView: View {
    @ObservedObject var viewModel: SettingsViewModel
    let onClose: () -> Void

    @State private var isConfirmingDeleteAll = false

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let generalError = viewModel.generalErrorMessage {
                        errorBanner(generalError)
                    }

                    hotkeySection
                    Divider()
                    cameraSection
                    Divider()
                    candidateAndLabelSection
                    Divider()
                    calibrationSection
                    Divider()
                    generalAndLoginItemSection
                    Divider()
                    permissionSection
                }
                .padding(20)
            }

            Divider()

            HStack {
                if viewModel.hasUnsavedCandidateDraft {
                    Label("入力エラーを修正すると自動で保存されます", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                Button("閉じる", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 620, minHeight: 540)
        .confirmationDialog(
            "保存済みのキャリブレーションをすべて削除しますか？",
            isPresented: $isConfirmingDeleteAll,
            titleVisibility: .visible
        ) {
            Button("すべて削除", role: .destructive) {
                viewModel.deleteAllCalibrations()
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text("削除すると視線推定は未キャリブレーション状態に戻ります。")
        }
    }

    // MARK: - 1. Hotkey Section

    private var hotkeySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("ホットキー")
                    .font(.headline)
                Spacer()
                Text(viewModel.settings.hotkey.displayName)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            }

            HStack(spacing: 10) {
                if viewModel.isRecordingHotkey {
                    Button("記録をキャンセル (Esc)") {
                        viewModel.cancelHotkeyRecording()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)

                    let preview = viewModel.recordingActiveModifiers.symbolString
                    Text(preview.isEmpty
                         ? "設定したいキーを押してください（単押し修飾キー / 修飾＋通常キー / F13〜F19）"
                         : "入力中: \(preview)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Button("キー入力を記録…") {
                        viewModel.beginHotkeyRecording()
                    }
                    .buttonStyle(.borderedProminent)

                    Button("デフォルトに戻す") {
                        viewModel.resetHotkeyToDefault()
                    }
                    .disabled(viewModel.settings.hotkey == .default)
                }
            }

            Picker("種類", selection: Binding(
                get: { viewModel.hotkeyKind },
                set: { viewModel.selectHotkeyKind($0) }
            )) {
                ForEach(HotkeyKindChoice.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .disabled(viewModel.isRecordingHotkey)

            switch viewModel.hotkeyKind {
            case .singleModifier:
                Picker("単押し修飾キー", selection: Binding(
                    get: { viewModel.selectedSingleModifier },
                    set: { viewModel.selectSingleModifier($0) }
                )) {
                    ForEach(ModifierKey.allCases, id: \.self) { key in
                        Text("\(key.displayName) (\(key.symbol))").tag(key)
                    }
                }
                .disabled(viewModel.isRecordingHotkey)

                Text("他キーや他修飾キーと併用せず短く離したときのみ発火します。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .keyCombination:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 14) {
                        Text("修飾キー:")
                            .font(.subheadline)
                        modifierToggle("⌃ Control", flag: .control)
                        modifierToggle("⌥ Option", flag: .option)
                        modifierToggle("⇧ Shift", flag: .shift)
                        modifierToggle("⌘ Command", flag: .command)
                    }

                    Picker("通常キー", selection: Binding(
                        get: { viewModel.combinationKeyCode },
                        set: { viewModel.updateKeyCombination(keyCode: $0, modifiers: viewModel.combinationModifiers) }
                    )) {
                        ForEach(PhysicalKeyCode.combinableKeyOptions, id: \.self) { code in
                            Text(code.displayName).tag(code)
                        }
                    }
                }
                .disabled(viewModel.isRecordingHotkey)

            case .functionKey:
                Picker("ファンクションキー", selection: Binding(
                    get: { viewModel.selectedFunctionKey },
                    set: { viewModel.selectFunctionKey($0) }
                )) {
                    ForEach(FunctionKey.allCases, id: \.self) { key in
                        Text(key.displayName).tag(key)
                    }
                }
                .disabled(viewModel.isRecordingHotkey)
            }

            if let error = viewModel.hotkeyErrorMessage {
                errorBanner(error)
            }
        }
    }

    private func modifierToggle(_ title: String, flag: ModifierFlags) -> some View {
        Toggle(title, isOn: Binding(
            get: { viewModel.combinationModifiers.contains(flag) },
            set: { isOn in
                var updated = viewModel.combinationModifiers
                if isOn {
                    updated.insert(flag)
                } else {
                    updated.remove(flag)
                }
                viewModel.updateKeyCombination(keyCode: viewModel.combinationKeyCode, modifiers: updated)
            }
        ))
        .toggleStyle(.checkbox)
    }

    // MARK: - 2. Camera Section

    private var cameraSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("カメラ")
                    .font(.headline)
                Spacer()
                Button("一覧を更新") {
                    viewModel.refreshCameras()
                }
                .controlSize(.small)
            }

            Picker("使用するカメラ", selection: Binding(
                get: { viewModel.preferredCameraUniqueID },
                set: { viewModel.selectPreferredCamera(uniqueID: $0) }
            )) {
                Text("自動（内蔵カメラ優先）").tag("")
                ForEach(viewModel.availableCameras, id: \.id) { camera in
                    let builtInBadge = camera.isBuiltIn ? "（内蔵）" : ""
                    Text("\(camera.localizedName)\(builtInBadge)").tag(camera.id.uniqueID)
                }
                if !viewModel.preferredCameraUniqueID.isEmpty,
                   !viewModel.availableCameras.contains(where: { $0.id.uniqueID == viewModel.preferredCameraUniqueID })
                {
                    Text("未接続のカメラ（\(viewModel.preferredCameraUniqueID)）")
                        .tag(viewModel.preferredCameraUniqueID)
                }
            }

            if let active = viewModel.selectedCamera {
                Text("現在の選択対象: \(active.localizedName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let notice = viewModel.cameraFallbackNotice {
                Label(notice, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: - 3. Candidate Display & Labels Section

    private var candidateAndLabelSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("候補表示とラベル文字")
                    .font(.headline)
                Spacer()
                Button("デフォルトに戻す") {
                    viewModel.resetCandidatesAndLabelsToDefault()
                }
                .controlSize(.small)
            }

            HStack {
                Text("1ページの表示上限")
                Spacer()
                Stepper(
                    value: Binding(
                        get: { viewModel.draftMaxCandidatesPerPage },
                        set: { viewModel.updateMaxCandidatesPerPage($0) }
                    ),
                    in: AppSettings.minMaxCandidatesPerPage...AppSettings.maxMaxCandidatesPerPage
                ) {
                    Text("\(viewModel.draftMaxCandidatesPerPage) 件")
                        .monospacedDigit()
                        .frame(minWidth: 44, alignment: .trailing)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("検索範囲の広さ")
                    Spacer()
                    let percent = Int((viewModel.draftSearchRadiusScale * (100.0 / 3.0)).rounded())
                    Text(String(format: "%.2f×（画面短辺の約 %d%%）", viewModel.draftSearchRadiusScale, percent))
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Slider(
                    value: Binding(
                        get: { viewModel.draftSearchRadiusScale },
                        set: { viewModel.updateSearchRadiusScale($0) }
                    ),
                    in: AppSettings.minSearchRadiusScale...AppSettings.maxSearchRadiusScale,
                    step: 0.05
                )

                HStack {
                    Text("狭い (0.5×)")
                    Spacer()
                    Text("標準 (1.0× = 画面短辺 1/3)")
                    Spacer()
                    Text("広い (2.0×)")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            if let candidateError = viewModel.candidateValidationErrorMessage {
                errorBanner(candidateError)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("ラベル文字の割り当て")
                    Spacer()
                    Text("有効文字数: \(viewModel.parsedLabelCount) / 必要: \(viewModel.draftMaxCandidatesPerPage) 以上")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(viewModel.labelValidationErrorMessage == nil ? Color.secondary : Color.red)
                }

                TextField(
                    "f j d k s l a g h r u e",
                    text: Binding(
                        get: { viewModel.draftLabelInput },
                        set: { viewModel.updateLabelInput($0) }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))

                Text("近い候補から順に割り当てます。半角英数字のみ・重複不可・表示上限数以上が必要です（Esc・Tab 等の予約キーや制御文字は不可）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let labelError = viewModel.labelValidationErrorMessage {
                    errorBanner(labelError)
                }
            }
        }
    }

    // MARK: - 4. Calibration Management Section

    private var calibrationSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("キャリブレーション管理")
                    .font(.headline)
                Spacer()
                Button("合わせ直しを実行…") {
                    viewModel.startRecalibration()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.canStartCalibration)

                Button("すべて削除", role: .destructive) {
                    isConfirmingDeleteAll = true
                }
                .disabled(viewModel.savedCalibrations.isEmpty)
            }

            if let reason = viewModel.calibrationDisabledReason {
                Text(reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error = viewModel.calibrationErrorMessage {
                errorBanner(error)
            }

            if viewModel.savedCalibrations.isEmpty {
                Text("保存済みのキャリブレーションはありません。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 8) {
                    ForEach(viewModel.savedCalibrations) { record in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(record.cameraDisplayName)
                                        .font(.subheadline.weight(.medium))
                                    if record.isActive {
                                        Text("使用中")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(Color.accentColor.opacity(0.16), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                Text("\(record.displaySummary) ・ \(record.modelModeText)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 8) {
                                    Text("保存日時: \(Self.dateFormatter.string(from: record.createdAt))")
                                    if let validation = record.validationSummary {
                                        Text("ズレ: \(validation)")
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("削除", role: .destructive) {
                                viewModel.deleteCalibration(for: record.key)
                            }
                            .controlSize(.small)
                        }
                        .padding(10)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    // MARK: - 5. Launch at Login Section

    private var generalAndLoginItemSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("起動設定")
                .font(.headline)

            Toggle(
                "macOS ログイン時に「ここかも」を自動起動する",
                isOn: Binding(
                    get: { viewModel.isLaunchAtLoginEnabled },
                    set: { viewModel.setLaunchAtLogin($0) }
                )
            )

            HStack(spacing: 8) {
                Text("システム登録状態: \(viewModel.loginItemStatus.statusDescription)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if viewModel.loginItemStatus == .requiresApproval {
                    Button("ログイン項目を開く") {
                        viewModel.openSystemSettingsLoginItems()
                    }
                    .controlSize(.small)
                    // 承認待ちはトグルがオフのため、登録を取り下げる操作を別に用意する。
                    Button("登録を解除") {
                        viewModel.setLaunchAtLogin(false)
                    }
                    .controlSize(.small)
                }
            }

            if let error = viewModel.loginItemErrorMessage {
                errorBanner(error)
            }
        }
    }

    // MARK: - 6. Permission Section

    private var permissionSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("権限の状態")
                    .font(.headline)
                Spacer()
                Button("権限の案内を開く…") {
                    viewModel.openOnboarding()
                }
                .controlSize(.small)
                Button("権限を再確認") {
                    viewModel.refreshPermissions()
                }
                .controlSize(.small)
            }

            permissionRow(
                title: "カメラ",
                statusText: viewModel.permissionSnapshot.isCameraAuthorized
                    ? "許可済み ✓"
                    : cameraStatusText(viewModel.permissionSnapshot.camera),
                isGranted: viewModel.permissionSnapshot.isCameraAuthorized,
                kind: .camera
            )

            permissionRow(
                title: "アクセシビリティ",
                statusText: viewModel.permissionSnapshot.isAccessibilityTrusted ? "許可済み ✓" : "未許可",
                isGranted: viewModel.permissionSnapshot.isAccessibilityTrusted,
                kind: .accessibility
            )

            if viewModel.permissionSnapshot.isInputMonitoringRequired {
                permissionRow(
                    title: "入力監視（この macOS 環境で必要）",
                    statusText: viewModel.permissionSnapshot.isInputMonitoringGranted ? "許可済み ✓" : "未許可",
                    isGranted: viewModel.permissionSnapshot.isInputMonitoringGranted,
                    kind: .inputMonitoring
                )
            }

            if let restartHint = viewModel.permissionState.restartGuidanceMessage {
                Text(restartHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func permissionRow(
        title: String,
        statusText: String,
        isGranted: Bool,
        kind: AppPermissionKind
    ) -> some View {
        HStack {
            Text(title)
                .font(.subheadline.weight(.medium))
            Text(statusText)
                .font(.caption)
                .foregroundStyle(isGranted ? .green : .orange)
            Spacer()
            Button("システム設定を開く") {
                viewModel.openSystemSettings(for: kind)
            }
            .controlSize(.small)
        }
    }

    private func cameraStatusText(_ status: CameraAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "許可済み ✓"
        case .notDetermined: return "未設定"
        case .denied: return "未許可"
        case .restricted: return "制限中"
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
    }
}
