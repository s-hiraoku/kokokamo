import Foundation
import XCTest
@testable import KokokamoCore

final class CandidatePaginationAndLayoutTests: XCTestCase {
    private let mainDisplay = DisplayInfo(
        uuid: "11111111-AAAA-BBBB-CCCC-000000000001",
        frame: QuartzRect(x: 0, y: 0, width: 1440, height: 900),
        backingScaleFactor: 2,
        isMain: true
    )
    private let leftDisplay = DisplayInfo(
        uuid: "22222222-DDDD-EEEE-FFFF-000000000002",
        frame: QuartzRect(x: -1920, y: -180, width: 1920, height: 1080),
        backingScaleFactor: 2,
        isMain: false
    )

    private func makeCandidate(
        id: Int,
        frame: QuartzRect,
        distance: Double? = nil,
        windowID: UInt32 = 100
    ) -> UIElementCandidate {
        UIElementCandidate(
            role: "AXButton",
            title: "Button \(id)",
            frame: frame,
            windowID: windowID,
            ownerPID: 500,
            windowZIndex: 0,
            actions: ["AXPress"],
            distanceFromGaze: distance ?? Double(id * 10)
        )
    }

    // MARK: - Label Assignment & 12-Item Cyclic Pagination

    func testDefaultHomeRowLabelAssignmentMatchesSpecOrder() {
        let candidates = (0..<12).map { index in
            makeCandidate(
                id: index,
                frame: QuartzRect(x: Double(100 + index * 40), y: 200, width: 32, height: 24),
                distance: Double(index) * 5.0
            )
        }

        let paginator = CandidatePaginator(candidates: candidates)
        XCTAssertEqual(paginator.pageSize, 12)
        XCTAssertEqual(paginator.totalPages, 1)

        guard let page = paginator.currentPage else {
            XCTFail("Expected non-nil first page")
            return
        }

        let expectedLabels = ["f", "j", "d", "k", "s", "l", "a", "g", "h", "r", "u", "e"]
        XCTAssertEqual(page.pageNumber, 1)
        XCTAssertEqual(page.totalPages, 1)
        XCTAssertEqual(page.totalCandidateCount, 12)
        XCTAssertEqual(page.items.map(\.binding.label), expectedLabels)
        XCTAssertEqual(page.items.map(\.binding.candidateIndex), Array(0..<12))
        XCTAssertEqual(
            page.items.map(\.binding.keyCode),
            expectedLabels.compactMap { PhysicalKeyCode(label: $0) }
        )
    }

    func testTwelveItemCyclicPaginationWrapsWithTabAndShiftTab() {
        let candidates = (0..<25).map { index in
            makeCandidate(
                id: index,
                frame: QuartzRect(x: Double(100 + (index % 5) * 60), y: Double(100 + (index / 5) * 40), width: 44, height: 26),
                distance: Double(index) * 8.0
            )
        }

        var paginator = CandidatePaginator(candidates: candidates)
        XCTAssertEqual(paginator.totalPages, 3)

        // Page 1 (0..<12)
        let page1 = paginator.currentPage
        XCTAssertEqual(page1?.pageIndex, 0)
        XCTAssertEqual(page1?.pageNumber, 1)
        XCTAssertEqual(page1?.totalPages, 3)
        XCTAssertEqual(page1?.items.count, 12)
        XCTAssertEqual(page1?.items.first?.binding.label, "f")
        XCTAssertEqual(page1?.items.first?.binding.candidateIndex, 0)
        XCTAssertEqual(page1?.items.last?.binding.label, "e")
        XCTAssertEqual(page1?.items.last?.binding.candidateIndex, 11)
        XCTAssertTrue(CandidateOverlayLayout.pagingHUDText(for: page1!).contains("1 / 3"))

        // Tab -> Page 2 (12..<24)
        let page2 = paginator.switchPage(.next)
        XCTAssertEqual(page2?.pageIndex, 1)
        XCTAssertEqual(page2?.pageNumber, 2)
        XCTAssertEqual(page2?.items.count, 12)
        XCTAssertEqual(page2?.items.first?.binding.label, "f")
        XCTAssertEqual(page2?.items.first?.binding.candidateIndex, 12)
        XCTAssertEqual(page2?.items.last?.binding.candidateIndex, 23)
        XCTAssertTrue(CandidateOverlayLayout.pagingHUDText(for: page2!).contains("2 / 3"))

        // Tab -> Page 3 (24..<25)
        let page3 = paginator.switchPage(.next)
        XCTAssertEqual(page3?.pageIndex, 2)
        XCTAssertEqual(page3?.pageNumber, 3)
        XCTAssertEqual(page3?.items.count, 1)
        XCTAssertEqual(page3?.items.first?.binding.label, "f")
        XCTAssertEqual(page3?.items.first?.binding.candidateIndex, 24)
        XCTAssertEqual(paginator.candidate(for: page3!.items[0].binding)?.title, "Button 24")

        // Tab at last page wraps back to Page 1
        let wrappedToFirst = paginator.switchPage(.next)
        XCTAssertEqual(wrappedToFirst?.pageIndex, 0)
        XCTAssertEqual(wrappedToFirst?.items.first?.binding.candidateIndex, 0)

        // Shift+Tab at Page 1 wraps back to Page 3
        let wrappedToLast = paginator.switchPage(.previous)
        XCTAssertEqual(wrappedToLast?.pageIndex, 2)
        XCTAssertEqual(wrappedToLast?.items.first?.binding.candidateIndex, 24)

        // Shift+Tab from Page 3 goes to Page 2
        let backToSecond = paginator.switchPage(.previous)
        XCTAssertEqual(backToSecond?.pageIndex, 1)
        XCTAssertEqual(backToSecond?.items.first?.binding.candidateIndex, 12)
    }

    func testConfigurablePageSizeAndSanitizedCustomLabels() {
        let candidates = (0..<12).map { index in
            makeCandidate(
                id: index,
                frame: QuartzRect(x: Double(100 + index * 30), y: 120, width: 24, height: 24)
            )
        }

        // 1ページ上限を 5 件に変更 → 12 件は 5, 5, 2 の 3 ページに分割される
        var customLimitPaginator = CandidatePaginator(
            candidates: candidates,
            maxCandidatesPerPage: 5
        )
        XCTAssertEqual(customLimitPaginator.pageSize, 5)
        XCTAssertEqual(customLimitPaginator.totalPages, 3)
        XCTAssertEqual(customLimitPaginator.currentPage?.items.map(\.binding.label), ["f", "j", "d", "k", "s"])
        XCTAssertEqual(customLimitPaginator.switchPage(.next)?.items.count, 5)
        XCTAssertEqual(customLimitPaginator.switchPage(.next)?.items.count, 2)

        // 重複・無効文字を除外した有効ラベル数が上限より少ない場合は有効ラベル数に合わせる
        let sanitizedPaginator = CandidatePaginator(
            candidates: candidates,
            labels: ["A", "a", " ", "S", "esc", "D"],
            maxCandidatesPerPage: 12
        )
        XCTAssertEqual(sanitizedPaginator.labels, ["a", "s", "d"])
        XCTAssertEqual(sanitizedPaginator.pageSize, 3)
        XCTAssertEqual(sanitizedPaginator.totalPages, 4)

        // 候補 0 件ではページ数 0・currentPage == nil
        var emptyPaginator = CandidatePaginator(candidates: [])
        XCTAssertEqual(emptyPaginator.totalPages, 0)
        XCTAssertNil(emptyPaginator.currentPage)
        XCTAssertNil(emptyPaginator.switchPage(.next))
        XCTAssertNil(emptyPaginator.switchPage(.previous))
    }

    // MARK: - Overlap Avoidance & Display Clamping

    func testDenseToolbarOverlapAvoidanceEliminatesAllPairwiseCollisions() {
        let layoutConfig = CandidateOverlayLayoutConfiguration(
            minLabelWidth: 24,
            labelHeight: 20,
            edgeInset: 2,
            minSpacing: 2
        )

        // ツールバーの密集アイコン 12 個（16x16 が 14pt 間隔で横に並ぶ）
        let toolbarCandidates = (0..<12).map { index in
            makeCandidate(
                id: index,
                frame: QuartzRect(x: 200.0 + Double(index) * 14.0, y: 40.0, width: 16.0, height: 16.0),
                distance: Double(index) * 2.0
            )
        }
        let page = CandidatePaginator(candidates: toolbarCandidates).currentPage!
        let placedByDisplay = CandidateOverlayLayout.layoutLabels(
            for: page.items,
            in: [mainDisplay],
            configuration: layoutConfig
        )
        let placed = placedByDisplay[mainDisplay.uuid.uppercased()] ?? []
        XCTAssertEqual(placed.count, 12)
        XCTAssertFalse(placed[0].wasAdjustedForOverlap, "Closest label should keep its preferred top-left anchor")
        XCTAssertTrue(placed.dropFirst().contains(where: \.wasAdjustedForOverlap))

        assertNoOverlapsAndWithinDisplay(placed, display: mainDisplay, config: layoutConfig)

        // 極端ケース: 12 個すべての要素が完全に同一座標にある場合でも重なりゼロかつ画面内
        let stackedCandidates = (0..<12).map { index in
            makeCandidate(
                id: index,
                frame: QuartzRect(x: 500, y: 300, width: 20, height: 20),
                distance: Double(index)
            )
        }
        let stackedPage = CandidatePaginator(candidates: stackedCandidates).currentPage!
        let stackedPlaced = CandidateOverlayLayout.layoutLabels(
            for: stackedPage.items,
            in: [mainDisplay],
            configuration: layoutConfig
        )[mainDisplay.uuid.uppercased()] ?? []
        XCTAssertEqual(stackedPlaced.count, 12)
        assertNoOverlapsAndWithinDisplay(stackedPlaced, display: mainDisplay, config: layoutConfig)
    }

    func testScreenEdgeClampingKeepsLabelsInsideMainAndNegativeCoordinateExternalDisplays() {
        let layoutConfig = CandidateOverlayLayoutConfiguration(
            minLabelWidth: 24,
            labelHeight: 20,
            edgeInset: 4,
            minSpacing: 2
        )

        // 4 隅・画面外はみ出し要素を含む候補（メイン画面 + 負座標の左画面）
        let edgeCandidates = [
            // メイン画面の左上・右上・左下・右下
            makeCandidate(id: 0, frame: QuartzRect(x: 0, y: 0, width: 24, height: 24)),
            makeCandidate(id: 1, frame: QuartzRect(x: 1425, y: 2, width: 20, height: 20)),
            makeCandidate(id: 2, frame: QuartzRect(x: 1, y: 882, width: 20, height: 20)),
            makeCandidate(id: 3, frame: QuartzRect(x: 1425, y: 885, width: 20, height: 20)),
            // 負座標の左画面 (-1920..<0, -180..<900) の左上・右下
            makeCandidate(id: 4, frame: QuartzRect(x: -1920, y: -180, width: 22, height: 22)),
            makeCandidate(id: 5, frame: QuartzRect(x: -18, y: 884, width: 18, height: 18)),
        ]
        let page = CandidatePaginator(candidates: edgeCandidates).currentPage!
        let placedByDisplay = CandidateOverlayLayout.layoutLabels(
            for: page.items,
            in: [mainDisplay, leftDisplay],
            configuration: layoutConfig
        )

        let mainPlaced = placedByDisplay[mainDisplay.uuid.uppercased()] ?? []
        let leftPlaced = placedByDisplay[leftDisplay.uuid.uppercased()] ?? []
        XCTAssertEqual(mainPlaced.count, 4)
        XCTAssertEqual(leftPlaced.count, 2)

        assertNoOverlapsAndWithinDisplay(mainPlaced, display: mainDisplay, config: layoutConfig)
        assertNoOverlapsAndWithinDisplay(leftPlaced, display: leftDisplay, config: layoutConfig)

        for label in mainPlaced + leftPlaced {
            XCTAssertTrue(label.wasClampedToDisplay, "Corner element label \(label.binding.label) should report clamping")
        }

        // 画面右下隅に 12 個の密集ボタンが固まっていても、全 12 ラベルが画面内に収まり重ならない
        let cornerCluster = (0..<12).map { index in
            makeCandidate(
                id: index,
                frame: QuartzRect(x: 1420, y: 880, width: 18, height: 18),
                distance: Double(index)
            )
        }
        let clusterPage = CandidatePaginator(candidates: cornerCluster).currentPage!
        let clusterPlaced = CandidateOverlayLayout.layoutLabels(
            for: clusterPage.items,
            in: [mainDisplay],
            configuration: layoutConfig
        )[mainDisplay.uuid.uppercased()] ?? []
        XCTAssertEqual(clusterPlaced.count, 12)
        assertNoOverlapsAndWithinDisplay(clusterPlaced, display: mainDisplay, config: layoutConfig)
    }

    func testCrossDisplayBoundaryGeneratesPlansForBothNeighboringDisplays() {
        let displays = [mainDisplay, leftDisplay]
        let gazeSnapshot = GazeSnapshot(
            point: QuartzPoint(x: 20, y: 400),
            timestamp: 10.0,
            modelMode: .headAndPupil
        )
        let candidates = [
            makeCandidate(id: 0, frame: QuartzRect(x: 12, y: 390, width: 60, height: 28), distance: 15),
            makeCandidate(id: 1, frame: QuartzRect(x: -70, y: 395, width: 60, height: 28), distance: 60),
            makeCandidate(id: 2, frame: QuartzRect(x: -140, y: 420, width: 60, height: 28), distance: 130),
        ]
        let page = CandidatePaginator(candidates: candidates).currentPage!

        let plans = CandidateOverlayLayout.makeDisplayPlans(
            for: .active(page: page, gazeSnapshot: gazeSnapshot, searchRadius: 300),
            in: displays
        )
        XCTAssertEqual(plans.count, 2)

        let mainPlan = plans.first { $0.display.uuid == mainDisplay.uuid }
        let leftPlan = plans.first { $0.display.uuid == leftDisplay.uuid }
        XCTAssertEqual(mainPlan?.labels.map(\.binding.label), ["f"])
        XCTAssertEqual(mainPlan?.showsPagingHUD, true)
        XCTAssertEqual(leftPlan?.labels.map(\.binding.label), ["j", "d"])
        XCTAssertEqual(leftPlan?.showsPagingHUD, false)
    }

    // MARK: - Helpers

    private func assertNoOverlapsAndWithinDisplay(
        _ placed: [PlacedCandidateLabel],
        display: DisplayInfo,
        config: CandidateOverlayLayoutConfiguration,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let minAllowedX = display.frame.minX + config.edgeInset - 1e-6
        let maxAllowedX = display.frame.maxX - config.edgeInset + 1e-6
        let minAllowedY = display.frame.minY + config.edgeInset - 1e-6
        let maxAllowedY = display.frame.maxY - config.edgeInset + 1e-6

        for label in placed {
            XCTAssertGreaterThanOrEqual(label.frame.minX, minAllowedX, file: file, line: line)
            XCTAssertLessThanOrEqual(label.frame.maxX, maxAllowedX, file: file, line: line)
            XCTAssertGreaterThanOrEqual(label.frame.minY, minAllowedY, file: file, line: line)
            XCTAssertLessThanOrEqual(label.frame.maxY, maxAllowedY, file: file, line: line)
        }

        for i in 0..<placed.count {
            for j in (i + 1)..<placed.count {
                let a = placed[i].frame
                let b = placed[j].frame
                let expandedA = QuartzRect(
                    x: a.x - config.minSpacing + 1e-6,
                    y: a.y - config.minSpacing + 1e-6,
                    width: a.width + (config.minSpacing - 1e-6) * 2,
                    height: a.height + (config.minSpacing - 1e-6) * 2
                )
                XCTAssertFalse(
                    expandedA.intersects(b),
                    "Labels \(placed[i].binding.label) \(a) and \(placed[j].binding.label) \(b) overlap or violate minSpacing",
                    file: file,
                    line: line
                )
            }
        }
    }
}
