import XCTest
@testable import VulmetKit

final class ResourceStateTests: XCTestCase {
    func testLoadingHasNoStaleValueOrError() {
        let state = ResourceState<Int>.loading
        XCTAssertTrue(state.isLoading)
        XCTAssertNil(state.value)
        XCTAssertNil(state.error)
    }

    func testReadyCarriesValue() {
        let state = ResourceState<Int>.ready(42)
        XCTAssertFalse(state.isLoading)
        XCTAssertEqual(state.value, 42)
        XCTAssertNil(state.error)
    }

    func testFailedCarriesRecoverableMessage() {
        let state = ResourceState<Int>.failed("network unavailable")
        XCTAssertFalse(state.isLoading)
        XCTAssertNil(state.value)
        XCTAssertEqual(state.error, "network unavailable")
    }
}
