/// Quartz グローバル座標系の点。メインディスプレイ左上が原点、Y軸下向き、ポイント単位。
/// アプリ内部の標準座標系。
public struct QuartzPoint: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Quartz グローバル座標系の矩形。(x, y) は左上の角。
public struct QuartzRect: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// AppKit グローバル座標系の点。メインディスプレイ左下が原点、Y軸上向き、ポイント単位。
public struct AppKitPoint: Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// AppKit グローバル座標系の矩形。(x, y) は左下の角。
public struct AppKitRect: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Quartz と AppKit のグローバル座標を相互変換する。
///
/// 両座標系はポイント単位で X 軸が共通のため、変換はメインディスプレイの高さを
/// 軸にした Y の反転だけになる。backingScaleFactor には依存しない。
public struct CoordinateConverter: Sendable {
    public let mainDisplayHeight: Double

    public init(mainDisplayHeight: Double) {
        self.mainDisplayHeight = mainDisplayHeight
    }

    /// メインディスプレイが一覧にない場合は nil。
    public init?(displays: [DisplayInfo]) {
        guard let main = displays.first(where: \.isMain) else { return nil }
        self.init(mainDisplayHeight: main.frame.height)
    }

    public func appKit(from point: QuartzPoint) -> AppKitPoint {
        AppKitPoint(x: point.x, y: mainDisplayHeight - point.y)
    }

    public func quartz(from point: AppKitPoint) -> QuartzPoint {
        QuartzPoint(x: point.x, y: mainDisplayHeight - point.y)
    }

    public func appKit(from rect: QuartzRect) -> AppKitRect {
        AppKitRect(
            x: rect.x,
            y: mainDisplayHeight - (rect.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }

    public func quartz(from rect: AppKitRect) -> QuartzRect {
        QuartzRect(
            x: rect.x,
            y: mainDisplayHeight - (rect.y + rect.height),
            width: rect.width,
            height: rect.height
        )
    }
}
