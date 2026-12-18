import XCTest
@testable import MacEverythingCore

final class EventBatchCoalescingTests: XCTestCase {
    private func roots(_ input: [String: Bool]) -> [String: Bool] {
        Dictionary(uniqueKeysWithValues: IndexUpdater.coalescedScanRoots(input))
    }

    func testComponentBoundariesAndReconcilePromotion() {
        let input: [String: Bool] = [
            "/fixture/tool": false, "/fixture/tool/child": false, "/fixture/tool/child/deep": true,
            "/fixture/tool-old": false, "/fixture/toolbox": false, "/fixture/toolbox/child": true,
            "/fixture/目录": false, "/fixture/目录/子目": true, "/fixture/目": false
        ]
        XCTAssertEqual(roots(input), ["/fixture/tool": true, "/fixture/tool-old": false,
                                      "/fixture/toolbox": true, "/fixture/目录": true, "/fixture/目": false])
        XCTAssertEqual(roots(["/": false, "/dir/child": true, "/dir": false]), ["/": true])
        XCTAssertEqual(roots([:]), [:])
        XCTAssertEqual(roots(["/only": false]), ["/only": false])
    }

    func testLargeSiblingBatchMatchesExpectedRootsAndFlags() {
        var events: [String: Bool] = [:], expected: [String: Bool] = [:]
        for i in 0..<1500 {
            let base = "/synthetic/dir-\(i)"
            events[base] = i.isMultiple(of: 3)
            events[base + "/child"] = i.isMultiple(of: 7)
            events[base + "/child/leaf"] = i.isMultiple(of: 11)
            expected[base] = i.isMultiple(of: 3) || i.isMultiple(of: 7) || i.isMultiple(of: 11)
        }
        XCTAssertEqual(roots(events), expected)
    }
}
