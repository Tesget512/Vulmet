import Foundation
import XCTest
@testable import VulmetKit

final class WineEngineBundleNormalizerTests: XCTestCase {
    private func makeFakeWineApp(at appURL: URL, includeFrameworks: Bool = true) throws {
        let fm = FileManager.default
        let binDir = appURL.appendingPathComponent("Contents/Resources/wine/bin", isDirectory: true)
        let macosDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: macosDir, withIntermediateDirectories: true)

        let wineBin = binDir.appendingPathComponent("wine")
        try "#!/bin/sh\necho wine-11.23\n".write(to: wineBin, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wineBin.path)

        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        try "<plist><dict><key>CFBundleIdentifier</key><string>org.winehq.wine-staging</string></dict></plist>"
            .write(to: plist, atomically: true, encoding: .utf8)

        if includeFrameworks {
            let fwDir = appURL.appendingPathComponent("Contents/Frameworks", isDirectory: true)
            try fm.createDirectory(at: fwDir, withIntermediateDirectories: true)
            try Data("dylib".utf8).write(to: fwDir.appendingPathComponent("libMoltenVK.dylib"))
        }
    }

    func testNormalizeExtractedGcenxTarballStripsAppShellAndCreatesNoIndexMarker() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-norm-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let enginesRoot = tmp.appendingPathComponent("Engines", isDirectory: true)
        let tagDir = enginesRoot.appendingPathComponent("v11.23", isDirectory: true)
        let nestedApp = tagDir.appendingPathComponent("Wine Staging.app", isDirectory: true)
        try makeFakeWineApp(at: nestedApp, includeFrameworks: true)
        let expectedNestedAppPath = nestedApp.resolvingSymlinksInPath().path

        var unregistered: [String] = []
        let result = try WineEngineBundleNormalizer.normalizeExtractedEngineDirectory(
            at: tagDir,
            enginesRoot: enginesRoot,
            unregisterBundle: { unregistered.append($0.resolvingSymlinksInPath().path) }
        )

        let unwrapped = try XCTUnwrap(result)
        XCTAssertEqual(unwrapped.destinationDir.standardizedFileURL, tagDir.standardizedFileURL)
        XCTAssertEqual(unwrapped.strippedAppNames, ["Wine Staging.app"])
        XCTAssertEqual(unregistered, [expectedNestedAppPath])
        XCTAssertFalse(fm.fileExists(atPath: nestedApp.path), "Outer .app bundle must be removed")
        XCTAssertTrue(WineEngineBundleNormalizer.hasWineBinary(in: tagDir.appendingPathComponent("engine")))
        XCTAssertTrue(fm.fileExists(atPath: tagDir.appendingPathComponent("frameworks/libMoltenVK.dylib").path))
        XCTAssertTrue(fm.fileExists(atPath: enginesRoot.appendingPathComponent(".metadata_never_index").path))
        XCTAssertTrue(WineEngineBundleNormalizer.findNestedAppBundles(in: enginesRoot).isEmpty)
    }

    func testImportLocalWineAppCopiesOnlyPlainDirectoriesWithoutAppShell() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let sourceApp = tmp.appendingPathComponent("Downloads/Wine Devel.app", isDirectory: true)
        try makeFakeWineApp(at: sourceApp, includeFrameworks: true)
        let enginesRoot = tmp.appendingPathComponent("Engines", isDirectory: true)

        let result = try WineEngineBundleNormalizer.importAppBundleAsPlainDirectory(
            sourceAppURL: sourceApp,
            enginesRoot: enginesRoot,
            unregisterBundle: { _ in }
        )

        XCTAssertEqual(result.destinationDir.lastPathComponent, "Wine Devel")
        XCTAssertNotEqual(result.destinationDir.pathExtension.lowercased(), "app")
        XCTAssertTrue(WineEngineBundleNormalizer.hasWineBinary(in: result.wineRoot))
        XCTAssertNotNil(result.frameworksDir)
        XCTAssertFalse(fm.fileExists(atPath: result.destinationDir.appendingPathComponent("Contents").path))
        XCTAssertTrue(fm.fileExists(atPath: enginesRoot.appendingPathComponent(".metadata_never_index").path))
        XCTAssertTrue(WineEngineBundleNormalizer.findNestedAppBundles(in: enginesRoot).isEmpty)
        // Source app outside Engines/ must remain untouched.
        XCTAssertTrue(fm.fileExists(atPath: sourceApp.path))
    }

    func testNormalizeLegacyTopLevelAppEntryInEnginesMigratesToPlainDirectory() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-legacy-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let enginesRoot = tmp.appendingPathComponent("Engines", isDirectory: true)
        let legacyApp = enginesRoot.appendingPathComponent("Wine Staging.app", isDirectory: true)
        try makeFakeWineApp(at: legacyApp, includeFrameworks: false)
        let expectedLegacyAppPath = legacyApp.resolvingSymlinksInPath().path

        var unregistered: [String] = []
        let result = try WineEngineBundleNormalizer.normalizeExtractedEngineDirectory(
            at: legacyApp,
            enginesRoot: enginesRoot,
            unregisterBundle: { unregistered.append($0.resolvingSymlinksInPath().path) }
        )

        let unwrapped = try XCTUnwrap(result)
        XCTAssertEqual(unwrapped.destinationDir.lastPathComponent, "Wine Staging")
        XCTAssertEqual(unregistered, [expectedLegacyAppPath])
        XCTAssertFalse(fm.fileExists(atPath: legacyApp.path))
        XCTAssertTrue(WineEngineBundleNormalizer.hasWineBinary(in: unwrapped.wineRoot))
        XCTAssertNil(unwrapped.frameworksDir)
        XCTAssertTrue(fm.fileExists(atPath: enginesRoot.appendingPathComponent(".metadata_never_index").path))
    }

    func testImportRejectsAppWithoutWineBinary() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("vulmet-invalid-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }

        let emptyApp = tmp.appendingPathComponent("NotWine.app", isDirectory: true)
        try fm.createDirectory(at: emptyApp.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let enginesRoot = tmp.appendingPathComponent("Engines", isDirectory: true)

        XCTAssertThrowsError(
            try WineEngineBundleNormalizer.importAppBundleAsPlainDirectory(
                sourceAppURL: emptyApp,
                enginesRoot: enginesRoot,
                unregisterBundle: { _ in }
            )
        ) { error in
            guard case WineEngineBundleNormalizer.NormalizerError.invalidWineAppBundle = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }
}
