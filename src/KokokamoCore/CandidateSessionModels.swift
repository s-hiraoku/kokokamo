import Foundation

/// ホットキー押下瞬間の視線推定スナップショット（将来のオンライン補正でも参照する）。
public struct GazeSnapshot: Equatable, Sendable {
    public let point: QuartzPoint
    public let timestamp: TimeInterval
    public let modelMode: GazeModelMode
    public let validationErrorMargin: Double?

    public init(
        point: QuartzPoint,
        timestamp: TimeInterval,
        modelMode: GazeModelMode,
        validationErrorMargin: Double? = nil
    ) {
        self.point = point
        self.timestamp = timestamp
        self.modelMode = modelMode
        self.validationErrorMargin = validationErrorMargin
    }
}

/// ホットキー押下時点での視線推定の取得可否。
public enum GazeSnapshotAvailability: Equatable, Sendable {
    case available(GazeSnapshot)
    case noFace
    case uncalibrated
    case cameraUnavailable
}

/// 候補取得不可・推定不能・クリック失敗時に表示する軽量フィードバック種別。
public enum CandidateFeedbackKind: Equatable, Sendable {
    case noFace
    case uncalibrated
    case cameraUnavailable
    case noCandidates
    case clickFailed

    public var message: String {
        switch self {
        case .noFace:
            return "顔未検出のため候補を表示できません"
        case .uncalibrated:
            return "キャリブレーションを実施してください"
        case .cameraUnavailable:
            return "カメラが停止中のため推定できません"
        case .noCandidates:
            return "周辺に押せる要素が見つかりませんでした"
        case .clickFailed:
            return "クリックを実行できませんでした"
        }
    }
}

/// 候補表示・選択・クリック実行の設定。
public struct CandidateSessionConfiguration: Equatable, Sendable {
    public static let defaultMaxCandidatesPerPage = 12
    public static let defaultFeedbackDisplayDuration: TimeInterval = 1.5

    /// 1 ページあたりの表示上限（デフォルト 12 件）。
    public var maxCandidatesPerPage: Int
    /// 近い候補から順に割り当てるラベル文字列（デフォルトはホームポジション優先 12 文字）。
    public var labelCharacters: [String]
    /// 明示指定の検索半径（`nil` の場合は画面短辺の 1/3 × `searchRadiusScale` と検証誤差から自動決定）。
    public var overrideSearchRadius: Double?
    /// 検索範囲の広さ倍率（デフォルト 1.0 = 画面短辺の 1/3 相当）。
    public var searchRadiusScale: Double
    /// クリック実行後のマウスカーソル移動ポリシー。
    public var postClickCursorPolicy: PostClickCursorPolicy
    /// 軽量フィードバック表示を自動で閉じるまでの時間（秒）。0 以下で自動クローズ無効。
    public var feedbackDisplayDuration: TimeInterval
    /// 要素探索から除外するプロセス ID（アプリ自身のオーバーレイ等を除外する用途）。
    public var excludedOwnerPIDs: Set<Int32>

    public init(
        maxCandidatesPerPage: Int = defaultMaxCandidatesPerPage,
        labelCharacters: [String] = CandidateLabelCatalog.defaultLabels,
        overrideSearchRadius: Double? = nil,
        searchRadiusScale: Double = AppSettings.defaultSearchRadiusScale,
        postClickCursorPolicy: PostClickCursorPolicy = .stayAtTarget,
        feedbackDisplayDuration: TimeInterval = defaultFeedbackDisplayDuration,
        excludedOwnerPIDs: Set<Int32> = []
    ) {
        self.maxCandidatesPerPage = max(1, maxCandidatesPerPage)
        self.labelCharacters = labelCharacters
        self.overrideSearchRadius = overrideSearchRadius
        self.searchRadiusScale = (searchRadiusScale.isFinite && searchRadiusScale > 0)
            ? searchRadiusScale
            : AppSettings.defaultSearchRadiusScale
        self.postClickCursorPolicy = postClickCursorPolicy
        self.feedbackDisplayDuration = feedbackDisplayDuration.isFinite ? max(0, feedbackDisplayDuration) : 0
        self.excludedOwnerPIDs = excludedOwnerPIDs
    }

    /// 無効・予約・重複キーを除去した正規化済みラベル列。空になった場合は既定セットを使う。
    public var normalizedLabels: [String] {
        let valid = Self.sanitizeLabels(labelCharacters)
        return valid.isEmpty ? CandidateLabelCatalog.defaultLabels : valid
    }

    /// 実際に 1 ページに表示する件数上限（設定上限と有効ラベル数の小さい方）。
    public var effectivePageSize: Int {
        min(max(1, maxCandidatesPerPage), normalizedLabels.count)
    }

    public static func sanitizeLabels(_ labels: [String]) -> [String] {
        var seen: Set<PhysicalKeyCode> = []
        var result: [String] = []
        result.reserveCapacity(labels.count)
        for label in labels {
            guard let keyCode = PhysicalKeyCode(label: label),
                  !keyCode.isReservedLabelKey,
                  seen.insert(keyCode).inserted else {
                continue
            }
            result.append(label.lowercased())
        }
        return result
    }
}

/// ラベル割り当てと対応する UI 要素候補の組。
public struct LabeledCandidate: Hashable, Sendable {
    public let binding: CandidateLabelBinding
    public let candidate: UIElementCandidate

    public init(binding: CandidateLabelBinding, candidate: UIElementCandidate) {
        self.binding = binding
        self.candidate = candidate
    }
}

/// 1 ページ分の候補ラベル情報。
public struct CandidatePage: Equatable, Sendable {
    /// 0 始まりの現在ページ番号。
    public let pageIndex: Int
    /// 総ページ数（1 以上）。
    public let totalPages: Int
    /// 全ページの合計候補数。
    public let totalCandidateCount: Int
    /// 現在ページに表示する候補一覧（近い順）。
    public let items: [LabeledCandidate]

    /// ユーザー表示向けの 1 始まりページ番号。
    public var pageNumber: Int { pageIndex + 1 }

    /// `InputControlEngine` へ登録する物理キー割り当て一覧。
    public var bindings: [CandidateLabelBinding] {
        items.map(\.binding)
    }

    public init(
        pageIndex: Int,
        totalPages: Int,
        totalCandidateCount: Int,
        items: [LabeledCandidate]
    ) {
        self.pageIndex = pageIndex
        self.totalPages = totalPages
        self.totalCandidateCount = totalCandidateCount
        self.items = items
    }
}

/// 近い順に並んだ候補一覧を固定件数ごとにページ分割し、`Tab` / `Shift+Tab` で循環切替するモデル。
public struct CandidatePaginator: Equatable, Sendable {
    public let candidates: [UIElementCandidate]
    public let labels: [String]
    public let pageSize: Int
    public private(set) var currentPageIndex: Int

    public var totalPages: Int {
        guard !candidates.isEmpty, pageSize > 0 else { return 0 }
        return (candidates.count + pageSize - 1) / pageSize
    }

    public var isEmpty: Bool {
        candidates.isEmpty
    }

    public init(
        candidates: [UIElementCandidate],
        labels: [String] = CandidateLabelCatalog.defaultLabels,
        maxCandidatesPerPage: Int = CandidateSessionConfiguration.defaultMaxCandidatesPerPage
    ) {
        let sanitized = CandidateSessionConfiguration.sanitizeLabels(labels)
        let effectiveLabels = sanitized.isEmpty ? CandidateLabelCatalog.defaultLabels : sanitized
        let clampedLimit = max(1, maxCandidatesPerPage)

        self.candidates = candidates
        self.labels = effectiveLabels
        self.pageSize = min(clampedLimit, effectiveLabels.count)
        self.currentPageIndex = 0
    }

    /// 現在ページの候補とラベル割り当てを返す。候補が 0 件の場合は `nil`。
    public var currentPage: CandidatePage? {
        page(at: currentPageIndex)
    }

    /// 指定ページ（0 始まり）の候補とラベル割り当てを返す。
    public func page(at index: Int) -> CandidatePage? {
        guard totalPages > 0, index >= 0, index < totalPages else { return nil }
        let start = index * pageSize
        let end = min(start + pageSize, candidates.count)
        let slice = Array(candidates[start..<end])
        let bindings = CandidateLabelCatalog.makeBindings(
            labels: labels,
            candidateCount: slice.count,
            startIndex: start
        )
        let items = zip(bindings, slice).map { LabeledCandidate(binding: $0, candidate: $1) }
        return CandidatePage(
            pageIndex: index,
            totalPages: totalPages,
            totalCandidateCount: candidates.count,
            items: items
        )
    }

    /// `Tab`（次ページ）／`Shift+Tab`（前ページ）で循環切替を行い、更新後のページを返す。
    @discardableResult
    public mutating func switchPage(_ direction: PageSwitchDirection) -> CandidatePage? {
        guard totalPages > 0 else { return nil }
        if totalPages > 1 {
            switch direction {
            case .next:
                currentPageIndex = (currentPageIndex + 1) % totalPages
            case .previous:
                currentPageIndex = (currentPageIndex - 1 + totalPages) % totalPages
            }
        }
        return currentPage
    }

    /// 選択された `CandidateLabelBinding` に対応する UI 要素候補を返す。
    public func candidate(for binding: CandidateLabelBinding) -> UIElementCandidate? {
        guard binding.candidateIndex >= 0, binding.candidateIndex < candidates.count else {
            return nil
        }
        return candidates[binding.candidateIndex]
    }
}

/// 候補選択オーバーレイの描画状態。
public enum CandidateOverlayState: Equatable, Sendable {
    case hidden
    case active(page: CandidatePage, gazeSnapshot: GazeSnapshot, searchRadius: Double)
    case feedback(kind: CandidateFeedbackKind, anchorPoint: QuartzPoint?)
}

/// 候補選択セッションのライフサイクル状態。
public enum CandidateSessionState: Equatable, Sendable {
    case idle
    case searching(snapshot: GazeSnapshot)
    case presenting(snapshot: GazeSnapshot, page: CandidatePage)
    case feedback(CandidateFeedbackKind)
}

/// ラベル選択・クリック完了時に上位層（将来のオンライン補正等）へ通知するイベント。
public struct CandidateSelectionEvent: Equatable, Sendable {
    /// ホットキー押下瞬間に記録した視線推定スナップショット。
    public let gazeSnapshot: GazeSnapshot
    /// 選択・クリックされた UI 要素候補。
    public let selectedCandidate: UIElementCandidate
    /// 実行したクリックアクション。
    public let clickAction: ClickAction
    /// クリックを送信した Quartz 座標（対象要素中心）。
    public let clickPoint: QuartzPoint
    /// 初期検索半径（ポイント）。
    public let initialSearchRadius: Double
    /// 実際に採用された検索半径（ポイント）。
    public let usedSearchRadius: Double
    /// 候補不足により検索範囲を段階拡張したかどうか（オンライン補正の除外判定に使用）。
    public let didExpandSearchRange: Bool
    /// 採用された拡張段階（0 が初期範囲）。
    public let expansionStage: Int
    /// 選択時のページ番号（0 始まり）。
    public let pageIndex: Int
    /// 総ページ数。
    public let totalPages: Int
    /// 全候補リスト内での順位（0 始まり）。
    public let candidateIndex: Int
    /// 全候補数。
    public let totalCandidateCount: Int
    /// 選択・クリック完了時刻（単調時計）。
    public let selectedAt: TimeInterval

    public init(
        gazeSnapshot: GazeSnapshot,
        selectedCandidate: UIElementCandidate,
        clickAction: ClickAction,
        clickPoint: QuartzPoint,
        initialSearchRadius: Double,
        usedSearchRadius: Double,
        didExpandSearchRange: Bool,
        expansionStage: Int,
        pageIndex: Int,
        totalPages: Int,
        candidateIndex: Int,
        totalCandidateCount: Int,
        selectedAt: TimeInterval
    ) {
        self.gazeSnapshot = gazeSnapshot
        self.selectedCandidate = selectedCandidate
        self.clickAction = clickAction
        self.clickPoint = clickPoint
        self.initialSearchRadius = initialSearchRadius
        self.usedSearchRadius = usedSearchRadius
        self.didExpandSearchRange = didExpandSearchRange
        self.expansionStage = expansionStage
        self.pageIndex = pageIndex
        self.totalPages = totalPages
        self.candidateIndex = candidateIndex
        self.totalCandidateCount = totalCandidateCount
        self.selectedAt = selectedAt
    }
}
