import Foundation

/// Quartz グローバル座標系の点。メインディスプレイ左上が原点、Y軸下向き、ポイント単位。
/// アプリ内部の標準座標系。
public struct QuartzPoint: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public func distance(to other: QuartzPoint) -> Double {
        hypot(x - other.x, y - other.y)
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

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }

    public var isEmpty: Bool {
        width <= 0 || height <= 0 || !x.isFinite || !y.isFinite || !width.isFinite || !height.isFinite
    }

    public var area: Double {
        isEmpty ? 0 : width * height
    }

    public var center: QuartzPoint {
        QuartzPoint(x: x + width / 2.0, y: y + height / 2.0)
    }

    public func contains(_ point: QuartzPoint) -> Bool {
        guard !isEmpty else { return false }
        return point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }

    /// 正の面積で重なっている場合に true（辺や点だけの接触は含まない）。
    public func intersects(_ other: QuartzRect) -> Bool {
        guard !isEmpty, !other.isEmpty else { return false }
        return minX < other.maxX && maxX > other.minX && minY < other.maxY && maxY > other.minY
    }

    /// 重なり部分の矩形。正の面積で交差しない場合は nil。
    public func intersection(_ other: QuartzRect) -> QuartzRect? {
        guard !isEmpty, !other.isEmpty else { return nil }
        let ix1 = max(minX, other.minX)
        let iy1 = max(minY, other.minY)
        let ix2 = min(maxX, other.maxX)
        let iy2 = min(maxY, other.maxY)
        guard ix2 > ix1, iy2 > iy1 else { return nil }
        return QuartzRect(x: ix1, y: iy1, width: ix2 - ix1, height: iy2 - iy1)
    }

    /// 2つの矩形の IoU (Intersection over Union)。
    public func intersectionOverUnion(with other: QuartzRect) -> Double {
        guard let inter = intersection(other) else { return 0 }
        let unionArea = area + other.area - inter.area
        guard unionArea > 0 else { return 0 }
        return inter.area / unionArea
    }

    /// 点からこの矩形までの最短距離（内部または辺上なら 0）。
    public func distance(to point: QuartzPoint) -> Double {
        guard !isEmpty else { return .infinity }
        let dx = max(minX - point.x, 0, point.x - maxX)
        let dy = max(minY - point.y, 0, point.y - maxY)
        return hypot(dx, dy)
    }

    /// 点からこの矩形の最も遠い頂点までの距離。
    public func maxDistanceToCorner(from point: QuartzPoint) -> Double {
        guard !isEmpty else { return 0 }
        let dx = max(abs(point.x - minX), abs(point.x - maxX))
        let dy = max(abs(point.y - minY), abs(point.y - maxY))
        return hypot(dx, dy)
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
