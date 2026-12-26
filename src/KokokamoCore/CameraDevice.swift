import Foundation

/// 利用可能なカメラ1台の情報。
public struct CameraDeviceInfo: Hashable, Codable, Sendable {
    public let id: CameraIdentifier
    public let localizedName: String
    public let isBuiltIn: Bool
    public let isConnected: Bool

    public init(
        id: CameraIdentifier,
        localizedName: String,
        isBuiltIn: Bool,
        isConnected: Bool = true
    ) {
        self.id = id
        self.localizedName = localizedName
        self.isBuiltIn = isBuiltIn
        self.isConnected = isConnected
    }
}

/// カメラ権限の状態。
public enum CameraAuthorizationStatus: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

/// カメラ選択の結果。
public struct CameraSelectionResult: Equatable, Sendable {
    public let selected: CameraDeviceInfo?
    public let usedFallback: Bool
    public let preferredCameraUnavailable: Bool

    public init(
        selected: CameraDeviceInfo?,
        usedFallback: Bool,
        preferredCameraUnavailable: Bool
    ) {
        self.selected = selected
        self.usedFallback = usedFallback
        self.preferredCameraUnavailable = preferredCameraUnavailable
    }
}

/// カメラ一覧の変化を表すイベント。
public struct CameraDeviceChangeEvent: Equatable, Sendable {
    public let devices: [CameraDeviceInfo]
    public let selected: CameraDeviceInfo?
    public let added: [CameraDeviceInfo]
    public let removed: [CameraDeviceInfo]

    public init(
        devices: [CameraDeviceInfo],
        selected: CameraDeviceInfo?,
        added: [CameraDeviceInfo],
        removed: [CameraDeviceInfo]
    ) {
        self.devices = devices
        self.selected = selected
        self.added = added
        self.removed = removed
    }
}

/// カメラ選択ロジック。
///
/// 1. 明示指定されたカメラが利用可能であればそれを選択する。
/// 2. 未指定（または指定カメラが利用不可）のときは、内蔵カメラを優先する。
/// 3. 内蔵カメラが利用できない環境（クラムシェル、Mac mini / Mac Studio 等）では、
///    利用可能な先頭のカメラへフォールバックする。
public enum CameraSelector {
    public static func select(
        from devices: [CameraDeviceInfo],
        preferredID: CameraIdentifier? = nil
    ) -> CameraSelectionResult {
        let connected = devices.filter(\.isConnected)
        guard !connected.isEmpty else {
            return CameraSelectionResult(
                selected: nil,
                usedFallback: false,
                preferredCameraUnavailable: preferredID != nil
            )
        }

        if let preferredID {
            if let matched = connected.first(where: { $0.id == preferredID }) {
                return CameraSelectionResult(
                    selected: matched,
                    usedFallback: false,
                    preferredCameraUnavailable: false
                )
            }
            let fallback = connected.first(where: \.isBuiltIn) ?? connected.first
            return CameraSelectionResult(
                selected: fallback,
                usedFallback: fallback != nil,
                preferredCameraUnavailable: true
            )
        }

        if let builtIn = connected.first(where: \.isBuiltIn) {
            return CameraSelectionResult(
                selected: builtIn,
                usedFallback: false,
                preferredCameraUnavailable: false
            )
        }

        return CameraSelectionResult(
            selected: connected.first,
            usedFallback: true,
            preferredCameraUnavailable: false
        )
    }

    public static func diff(
        previous: [CameraDeviceInfo],
        current: [CameraDeviceInfo],
        selected: CameraDeviceInfo?
    ) -> CameraDeviceChangeEvent {
        let previousIDs = Set(previous.map(\.id))
        let currentIDs = Set(current.map(\.id))
        let added = current.filter { !previousIDs.contains($0.id) }
        let removed = previous.filter { !currentIDs.contains($0.id) }
        return CameraDeviceChangeEvent(
            devices: current,
            selected: selected,
            added: added,
            removed: removed
        )
    }
}

/// 利用可能なカメラ一覧の取得と接続変化の監視。テストでは差し替える。
public protocol CameraDiscovering: AnyObject {
    func availableCameras() -> [CameraDeviceInfo]
    func startObservingChanges(_ handler: @escaping @Sendable ([CameraDeviceInfo]) -> Void)
    func stopObservingChanges()
}

/// カメラ権限の確認と要求。テストでは差し替える。
public protocol CameraAuthorizationChecking: Sendable {
    func currentStatus() -> CameraAuthorizationStatus
    func requestAccess() async -> Bool
}
