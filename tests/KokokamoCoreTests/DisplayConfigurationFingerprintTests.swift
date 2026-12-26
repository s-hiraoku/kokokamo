import Foundation
import XCTest
import KokokamoCore

final class DisplayConfigurationFingerprintTests: XCTestCase {
    private let main = DisplayInfo(
        uuid: "AAAA",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2,
        isMain: true
    )
    private let left = DisplayInfo(
        uuid: "BBBB",
        frame: QuartzRect(x: -1920, y: -180, width: 1920, height: 1080),
        backingScaleFactor: 1,
        isMain: false
    )

    func testNormalizesOrderAndUUIDCase() {
        var lowercased = left
        lowercased.uuid = "bbbb"
        let fingerprint = DisplayConfigurationFingerprint([lowercased, main])

        XCTAssertEqual(fingerprint, DisplayConfigurationFingerprint([main, left]))
        XCTAssertEqual(fingerprint.displays.map(\.uuid), ["AAAA", "BBBB"])
    }

    func testDetectsChangedUUIDPlacementAndSize() {
        let original = DisplayConfigurationFingerprint([main, left])

        var otherUUID = left
        otherUUID.uuid = "CCCC"
        var moved = left
        moved.frame.x = 1440
        var resized = left
        resized.frame.width = 2560

        for changed in [otherUUID, moved, resized] {
            XCTAssertNotEqual(original, DisplayConfigurationFingerprint([main, changed]))
        }
        XCTAssertNotEqual(original, DisplayConfigurationFingerprint([main]))
    }

    func testCodableRoundTrip() throws {
        let original = DisplayConfigurationFingerprint([main, left])
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(DisplayConfigurationFingerprint.self, from: data)

        XCTAssertEqual(decoded, original)
    }

    func testDecodingNormalizes() throws {
        let json = """
        {"displays":[
          {"uuid":"bbbb","x":-1920,"y":-180,"width":1920,"height":1080},
          {"uuid":"aaaa","x":0,"y":0,"width":1440,"height":900}
        ]}
        """
        let decoded = try JSONDecoder().decode(
            DisplayConfigurationFingerprint.self,
            from: Data(json.utf8)
        )

        XCTAssertEqual(decoded, DisplayConfigurationFingerprint([main, left]))
    }
}
