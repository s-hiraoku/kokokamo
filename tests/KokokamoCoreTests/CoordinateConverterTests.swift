import XCTest
import KokokamoCore

final class CoordinateConverterTests: XCTestCase {
    private let converter = CoordinateConverter(mainDisplayHeight: 900)

    /// メイン 1440x900 の周囲に画面を置いた場合の (Quartz, 期待する AppKit)。
    private let layouts: [(name: String, quartz: QuartzRect, appKit: AppKitRect)] = [
        ("main",
         QuartzRect(x: 0, y: 0, width: 1440, height: 900),
         AppKitRect(x: 0, y: 0, width: 1440, height: 900)),
        ("left (negative x)",
         QuartzRect(x: -1920, y: 0, width: 1920, height: 1080),
         AppKitRect(x: -1920, y: -180, width: 1920, height: 1080)),
        ("right",
         QuartzRect(x: 1440, y: 200, width: 1920, height: 1080),
         AppKitRect(x: 1440, y: -380, width: 1920, height: 1080)),
        ("above (negative y)",
         QuartzRect(x: -240, y: -1440, width: 2560, height: 1440),
         AppKitRect(x: -240, y: 900, width: 2560, height: 1440)),
        ("below",
         QuartzRect(x: 100, y: 900, width: 1280, height: 720),
         AppKitRect(x: 100, y: -720, width: 1280, height: 720)),
    ]

    func testRectConversionAcrossLayouts() {
        for layout in layouts {
            XCTAssertEqual(converter.appKit(from: layout.quartz), layout.appKit, layout.name)
            XCTAssertEqual(converter.quartz(from: layout.appKit), layout.quartz, layout.name)
        }
    }

    func testPointConversionMapsRectCorners() {
        for layout in layouts {
            let topLeft = QuartzPoint(x: layout.quartz.x, y: layout.quartz.y)
            let expected = AppKitPoint(x: layout.appKit.x, y: layout.appKit.y + layout.appKit.height)
            XCTAssertEqual(converter.appKit(from: topLeft), expected, layout.name)
            XCTAssertEqual(converter.quartz(from: expected), topLeft, layout.name)
        }
    }

    func testMixedScaleFactorsDoNotAffectConversion() throws {
        for (mainScale, otherScale) in [(2.0, 1.0), (1.0, 2.0)] {
            let displays = [
                DisplayInfo(
                    uuid: "B",
                    frame: QuartzRect(x: -1920, y: -100, width: 1920, height: 1080),
                    backingScaleFactor: otherScale,
                    isMain: false
                ),
                DisplayInfo(
                    uuid: "A",
                    frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
                    backingScaleFactor: mainScale,
                    isMain: true
                ),
            ]
            let converter = try XCTUnwrap(CoordinateConverter(displays: displays))
            XCTAssertEqual(
                converter.appKit(from: displays[0].frame),
                AppKitRect(x: -1920, y: -80, width: 1920, height: 1080)
            )
        }
    }

    func testConverterRequiresMainDisplay() {
        XCTAssertNil(CoordinateConverter(displays: []))
    }
}
