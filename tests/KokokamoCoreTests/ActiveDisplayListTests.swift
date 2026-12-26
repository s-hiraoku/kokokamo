import CoreGraphics
import XCTest
@testable import KokokamoCore

final class ActiveDisplayListTests: XCTestCase {
    /// 呼び出しのたびに、次の応答（エラーと接続中の ID）を返す CGGetActiveDisplayList の代役。
    private func query(_ responses: [(CGError, [CGDirectDisplayID])]) -> ActiveDisplayList.Query {
        var remaining = responses
        return { maxCount, buffer, count in
            let (error, ids) = remaining.removeFirst()
            guard error == .success else { return error }
            if let buffer {
                let filled = ids.prefix(Int(maxCount))
                for (index, id) in filled.enumerated() {
                    buffer[index] = id
                }
                count?.pointee = UInt32(filled.count)
            } else {
                count?.pointee = UInt32(ids.count)
            }
            return .success
        }
    }

    private func assertThrows(
        _ expected: DisplayQueryError,
        _ responses: [(CGError, [CGDirectDisplayID])],
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try ActiveDisplayList.ids(query: query(responses)), line: line) { error in
            XCTAssertEqual(error as? DisplayQueryError, expected, line: line)
        }
    }

    func testReturnsAllIDs() throws {
        let stable: (CGError, [CGDirectDisplayID]) = (.success, [1, 2])

        XCTAssertEqual(try ActiveDisplayList.ids(query: query([stable, stable, stable])), [1, 2])
    }

    func testNoDisplaysIsEmptyNotError() throws {
        XCTAssertEqual(try ActiveDisplayList.ids(query: query([(.success, [])])), [])
    }

    func testThrowsWhenAnyCallFails() {
        let ok: (CGError, [CGDirectDisplayID]) = (.success, [1])
        let failed: (CGError, [CGDirectDisplayID]) = (.failure, [])

        assertThrows(.listUnavailable(.failure), [failed])
        assertThrows(.listUnavailable(.failure), [ok, failed])
        assertThrows(.listUnavailable(.failure), [ok, ok, failed])
    }

    func testThrowsWhenCountChanges() {
        let one: (CGError, [CGDirectDisplayID]) = (.success, [1])
        let two: (CGError, [CGDirectDisplayID]) = (.success, [1, 2])

        assertThrows(.configurationChanged, [one, two, two])
        assertThrows(.configurationChanged, [two, one, one])
    }
}
