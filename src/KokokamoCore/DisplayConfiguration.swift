/// 接続中のディスプレイ1台の情報。
public struct DisplayInfo: Hashable, Sendable {
    /// 再起動や再接続をまたいで使える永続 UUID。
    public var uuid: String
    /// Quartz グローバル座標系の範囲。大きさは論理解像度（ポイント）と一致する。
    public var frame: QuartzRect
    public var backingScaleFactor: Double
    public var isMain: Bool

    public init(uuid: String, frame: QuartzRect, backingScaleFactor: Double, isMain: Bool) {
        self.uuid = uuid
        self.frame = frame
        self.backingScaleFactor = backingScaleFactor
        self.isMain = isMain
    }
}

/// ディスプレイ一覧の取得元。テストでは差し替える。
@MainActor
public protocol DisplayProviding {
    /// 一覧の全体を取得できないときは throw する。空の配列は画面がないことを表す。
    func currentDisplays() throws -> [DisplayInfo]
}

/// 画面構成を表す永続キー。UUID・配置・論理解像度だけを持ち、並び順に依存しない。
public struct DisplayConfigurationFingerprint: Hashable, Codable, Sendable {
    public struct Display: Hashable, Codable, Sendable {
        public let uuid: String
        public let x: Int
        public let y: Int
        public let width: Int
        public let height: Int

        public init(uuid: String, x: Int, y: Int, width: Int, height: Int) {
            self.uuid = uuid.uppercased()
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                uuid: try values.decode(String.self, forKey: .uuid),
                x: try values.decode(Int.self, forKey: .x),
                y: try values.decode(Int.self, forKey: .y),
                width: try values.decode(Int.self, forKey: .width),
                height: try values.decode(Int.self, forKey: .height)
            )
        }
    }

    /// 正規化済み（UUID 順）。
    public let displays: [Display]

    public init(displays: [Display]) {
        self.displays = displays.sorted {
            ($0.uuid, $0.x, $0.y, $0.width, $0.height) < ($1.uuid, $1.x, $1.y, $1.width, $1.height)
        }
    }

    public init(_ infos: [DisplayInfo]) {
        self.init(displays: infos.map {
            Display(
                uuid: $0.uuid,
                x: Int($0.frame.x.rounded()),
                y: Int($0.frame.y.rounded()),
                width: Int($0.frame.width.rounded()),
                height: Int($0.frame.height.rounded())
            )
        })
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(displays: try values.decode([Display].self, forKey: .displays))
    }
}
