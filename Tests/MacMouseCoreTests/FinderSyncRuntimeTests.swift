import XCTest
@testable import MacMouseCore

final class FinderSyncRuntimeTests: XCTestCase {
    func testDisconnectAndStaleReceiptsDoNotClaimAnActiveMenu() {
        let reports = [
            FinderSyncRuntimeReport(pid: 8, build: "1", status: .serving),
            FinderSyncRuntimeReport(pid: 9, build: "2", status: .ready),
            FinderSyncRuntimeReport(pid: 0, build: "2", status: .serving)
        ]
        XCTAssertEqual(FinderSyncRuntimeReport.current(in: reports, build: "2") { $0 != 9 }, .offline)
        XCTAssertEqual(FinderSyncRuntimeReport.current(in: reports, build: "2") { _ in true }, .ready)
    }

    func testNewOpenPanelDoesNotOverwriteLiveFinderMenuStatus() throws {
        let first = FinderSyncRuntimeReport(pid: 10, build: "1", status: .serving)
        let other = FinderSyncRuntimeReport(pid: 20, build: "1", status: .ready)
        let reports = other.replacingPrevious(in: [first])
        let data = try JSONEncoder().encode(reports)
        let decoded = try XCTUnwrap(FinderSyncRuntimeReport.decode(data))
        XCTAssertEqual(FinderSyncRuntimeReport.current(in: decoded, build: "1") { _ in true }, .serving)
        let missing = FinderSyncRuntimeReport(pid: 10, build: "1", status: .snapshotUnavailable)
        let update = missing.replacingPrevious(in: decoded)
        XCTAssertEqual(update.count, 2)
        XCTAssertEqual(FinderSyncRuntimeReport.current(in: update, build: "1") { _ in true }, .snapshotUnavailable)
        XCTAssertEqual(FinderSyncRuntimeReport.current(in: update, build: "1") { $0 == 20 }, .ready)
    }

    func testReportsRemainBoundedAfterRestarts() {
        var reports = [FinderSyncRuntimeReport(pid: 50, build: "old", status: .serving)]
        for pid in 1...40 {
            reports = FinderSyncRuntimeReport(pid: Int32(pid), build: "2", status: .ready)
                .replacingPrevious(in: reports)
        }
        XCTAssertEqual(reports.count, 16)
        XCTAssertEqual(reports.first?.pid, 40)
        XCTAssertTrue(reports.allSatisfy { $0.build == "2" })
        XCTAssertEqual(FinderSyncRuntimeReport.current(in: reports, build: "2") { _ in false }, .offline)
    }

    func testMalformedAndOversizedReportsAreIgnored() {
        XCTAssertNil(FinderSyncRuntimeReport.decode(Data("unknown".utf8)))
        let oversized = Data(repeating: 32, count: 8192) + Data("[]".utf8)
        XCTAssertNil(FinderSyncRuntimeReport.decode(oversized))
    }
}
