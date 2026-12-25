import AppKit
import ColorSync

/// CoreGraphics / AppKit から接続中のディスプレイを取得する。
public struct SystemDisplayProvider: DisplayProviding {
    public init() {}

    public func currentDisplays() -> [DisplayInfo] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }

        let screenNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
        var scales: [CGDirectDisplayID: Double] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[screenNumberKey] as? NSNumber {
                scales[number.uint32Value] = Double(screen.backingScaleFactor)
            }
        }

        return ids.prefix(Int(count)).compactMap { id in
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else {
                return nil
            }
            let bounds = CGDisplayBounds(id)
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
