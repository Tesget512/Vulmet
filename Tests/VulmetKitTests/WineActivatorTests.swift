import XCTest
@testable import VulmetKit

final class WineActivatorTests: XCTestCase {
    func testParsesWinePrefixAndProgramTail() throws {
        let command = try WineActivatorCommand.parse([
            "--wine", "/Applications/Wine/bin/wine",
            "--prefix", "/tmp/Prefixes/Steam",
            "--",
            #"C:\Program Files (x86)\Steam\steam.exe"#,
            "-silent",
        ])
        XCTAssertEqual(command.wine, "/Applications/Wine/bin/wine")
        XCTAssertEqual(command.prefix, "/tmp/Prefixes/Steam")
        XCTAssertEqual(
            command.program,
            [#"C:\Program Files (x86)\Steam\steam.exe"#, "-silent"]
        )
    }

    func testRejectsMissingProgram() {
        XCTAssertThrowsError(
            try WineActivatorCommand.parse(["--wine", "/tmp/wine", "--"])
        ) { error in
            XCTAssertTrue(error is WineActivatorError)
        }
    }
}
