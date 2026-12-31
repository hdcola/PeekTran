import XCTest
@testable import PeekTranCore

final class InputMonitoringStatusTests: XCTestCase {
    func testPreflightGrantedCounts() {
        XCTAssertTrue(InputMonitoringStatus.isGranted(preflight: true, listenerActive: false))
    }

    func testWorkingListenerCountsEvenWhenPreflightSaysNo() {
        XCTAssertTrue(InputMonitoringStatus.isGranted(preflight: false, listenerActive: true))
    }

    func testNeitherIsNotGranted() {
        XCTAssertFalse(InputMonitoringStatus.isGranted(preflight: false, listenerActive: false))
    }

    func testRunningListenerIsNotRestarted() {
        XCTAssertFalse(InputMonitoringStatus.needsListenerRestart(listenerActive: true))
        XCTAssertTrue(InputMonitoringStatus.needsListenerRestart(listenerActive: false))
    }
}
