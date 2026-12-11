import Foundation
import XCTest
@testable import VulmetKit

final class VulmetPathsTests: XCTestCase {
    func testUsesExplicitDataDirectoryWhenPresent() {
        let vulmetSupport = URL(fileURLWithPath: "/tmp/Vulmet E2E")
        let legacySupport = URL(fileURLWithPath: "/tmp/Port86 E2E")
        let vulmetResult = VulmetPaths.supportDirectory(
            environment: [
                "VULMET_DATA_DIR": vulmetSupport.path,
                "PORT86_DATA_DIR": legacySupport.path,
            ],
            applicationSupport: URL(fileURLWithPath: "/Users/example/Library/Application Support")
        )
        XCTAssertEqual(
            vulmetResult.standardizedFileURL.path,
            vulmetSupport.standardizedFileURL.path
        )

        let support = URL(fileURLWithPath: "/tmp/Port86 E2E")
        let result = VulmetPaths.supportDirectory(
            environment: ["PORT86_DATA_DIR": support.path],
            applicationSupport: URL(fileURLWithPath: "/Users/example/Library/Application Support")
        )
        XCTAssertEqual(
            result.standardizedFileURL.path,
            support.standardizedFileURL.path
        )
    }

    func testFallsBackToApplicationSupportVulmet() {
        let appSupport = URL(fileURLWithPath: "/tmp/Application Support")
        let result = VulmetPaths.supportDirectory(
            environment: [:],
            applicationSupport: appSupport
        )
        XCTAssertEqual(
            result.path,
            appSupport.appendingPathComponent("Vulmet").path
        )
    }

    func testBlankOverrideDoesNotChangeDefaultRoot() {
        let appSupport = URL(fileURLWithPath: "/tmp/Application Support")
        let result = VulmetPaths.supportDirectory(
            environment: ["VULMET_DATA_DIR": "   ", "PORT86_DATA_DIR": "   "],
            applicationSupport: appSupport
        )
        XCTAssertEqual(
            result.path,
            appSupport.appendingPathComponent("Vulmet").path
        )
    }
}
