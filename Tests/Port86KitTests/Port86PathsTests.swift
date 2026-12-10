import Foundation
import XCTest
@testable import Port86Kit

final class Port86PathsTests: XCTestCase {
    func testUsesExplicitDataDirectoryWhenPresent() {
        let vulmetSupport = URL(fileURLWithPath: "/tmp/Vulmet E2E")
        let legacySupport = URL(fileURLWithPath: "/tmp/Port86 E2E")
        let vulmetResult = Port86Paths.supportDirectory(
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
        let result = Port86Paths.supportDirectory(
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
        let result = Port86Paths.supportDirectory(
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
        let result = Port86Paths.supportDirectory(
            environment: ["VULMET_DATA_DIR": "   ", "PORT86_DATA_DIR": "   "],
            applicationSupport: appSupport
        )
        XCTAssertEqual(
            result.path,
            appSupport.appendingPathComponent("Vulmet").path
        )
    }
}
