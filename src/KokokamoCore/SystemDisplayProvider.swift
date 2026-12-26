import AppKit
import ColorSync

/// ディスプレイ一覧を完全な形で取得できなかったことを表す。画面がない場合（空の配列）とは区別する。
public enum DisplayQueryError: Error, Equatable {
    /// CGGetActiveDisplayList が失敗した。
    case listUnavailable(CGError)
    /// 取得の途中でディスプレイの構成が変わった（数の変化や取り外し）。
    case configurationChanged
    /// 永続 UUID を取得できないディスプレイがあった。
    case uuidUnavailable(CGDirectDisplayID)
}

/// CoreGraphics / AppKit から接続中のディスプレイを取得する。
public struct SystemDisplayProvider: DisplayProviding {
    public init() {}

    public func currentDisplays() throws -> [DisplayInfo] {
        let ids = try ActiveDisplayList.ids(query: CGGetActiveDisplayList)

        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
        var scales: [CGDirectDisplayID: Double] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[screenNumberKey] as? NSNumber {
                scales[number.uint32Value] = Double(screen.backingScaleFactor)
            }
        }

        return try ids.map { id in
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else {
                throw DisplayQueryError.uuidUnavailable(id)
            }
            let bounds = CGDisplayBounds(id)
            // ID の列挙後に取り外された画面は CGRectZero になる。
            guard !bounds.isEmpty else {
                throw DisplayQueryError.configurationChanged
            }
            return DisplayInfo(
                uuid: CFUUIDCreateString(nil, uuid) as String,
                frame: QuartzRect(
                    x: Double(bounds.origin.x),
                    y: Double(bounds.origin.y),
                    width: Double(bounds.width),
                    height: Double(bounds.height)
                ),
                backingScaleFactor: scales[id] ?? 1,
                isMain: id == CGMainDisplayID()
            )
        }
    }
}

/// CGGetActiveDisplayList の呼び出し手順。テストでは `query` を差し替える。
enum ActiveDisplayList {
    typealias Query = (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError

    static func ids(query: Query) throws -> [CGDirectDisplayID] {
        let expected = try count(query: query)
        guard expected > 0 else { return [] }

        var ids = [CGDirectDisplayID](repeating: 0, count: Int(expected))
        var filled: UInt32 = 0
        let error = query(expected, &ids, &filled)
        guard error == .success else { throw DisplayQueryError.listUnavailable(error) }

        // 数が増えても2回目は確保した件数までしか返らないので、数え直して確かめる。
        let current = try count(query: query)
        guard filled == expected, current == expected else {
            throw DisplayQueryError.configurationChanged
        }
        return ids
    }

    private static func count(query: Query) throws -> UInt32 {
        var count: UInt32 = 0
        let error = query(0, nil, &count)
        guard error == .success else { throw DisplayQueryError.listUnavailable(error) }
        return count
    }
}
