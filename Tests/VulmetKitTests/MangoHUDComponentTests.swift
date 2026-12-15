import Foundation
import XCTest
@testable import VulmetKit

final class MangoHUDComponentTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var resources: URL { root.appendingPathComponent("Resources") }
    private var bundled: URL { resources.appendingPathComponent("layers/mangohud/explicit_layer.d") }
    private var package: URL { root.appendingPathComponent("New version") }
    private var layer: URL { package.appendingPathComponent("explicit_layer.d") }
    private var component: MangoHUDComponent {
        MangoHUDComponent(resourcesDirectory: resources, supportDirectory: root.appendingPathComponent("Support"))
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    private func makeLayer(
        at directory: URL,
        name: String = MangoHUDComponent.layerName,
        path: String = "./libMangoHud.dylib",
        payload: String = "fixture"
    ) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let json = try JSONSerialization.data(withJSONObject: ["layer": ["name": name, "library_path": path]])
        try json.write(to: directory.appendingPathComponent("MangoHud.x86_64.json"))
        try Data(payload.utf8).write(to: directory.appendingPathComponent("libMangoHud.dylib"))
    }

    func testOverrideWinsUntilRestoredAndNeverChangesBundleOrSource() throws {
        try makeLayer(at: bundled, payload: "bundled")
        XCTAssertEqual(component.status().directory, bundled.path)
        try makeLayer(at: layer)
        try Data("{}".utf8).write(to: layer.appendingPathComponent("unrelated.json"))
        try component.install(from: package)

        let status = component.status()
        XCTAssertEqual(status.source, "override")
        XCTAssertEqual(status.bundledDirectory, bundled.path)
        let installed = URL(fileURLWithPath: try XCTUnwrap(status.directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: installed.appendingPathComponent("unrelated.json").path))
        try makeLayer(at: layer, payload: "update")
        try component.install(from: layer)
        XCTAssertEqual(try Data(contentsOf: installed.appendingPathComponent("libMangoHud.dylib")), Data("update".utf8))

        try component.restore()
        XCTAssertEqual(component.status().source, "bundled")
        XCTAssertEqual(component.status().directory, bundled.path)
        XCTAssertEqual(try Data(contentsOf: layer.appendingPathComponent("libMangoHud.dylib")), Data("update".utf8))
        XCTAssertEqual(try Data(contentsOf: bundled.appendingPathComponent("libMangoHud.dylib")), Data("bundled".utf8))
    }

    func testInvalidImportsPreserveLastWorkingOverride() throws {
        try makeLayer(at: layer)
        try component.install(from: layer)
        let working = component.status()
        XCTAssertEqual(working.source, "override")
        for path in ["/tmp/libMangoHud.dylib", "../libMangoHud.dylib", "libMangoHud.dylib", "./other.dylib"] {
            try makeLayer(at: layer, path: path)
            XCTAssertThrowsError(try component.install(from: layer))
        }
        try makeLayer(at: layer, name: "VK_LAYER_MESA_overlay")
        XCTAssertThrowsError(try component.install(from: layer))
        try makeLayer(at: layer, payload: "")
        XCTAssertThrowsError(try component.install(from: layer))

        let dylib = layer.appendingPathComponent("libMangoHud.dylib")
        try FileManager.default.removeItem(at: dylib)
        XCTAssertThrowsError(try component.install(from: layer))
        try FileManager.default.createSymbolicLink(at: dylib, withDestinationURL: layer.appendingPathComponent("MangoHud.x86_64.json"))
        XCTAssertThrowsError(try component.install(from: layer))
        XCTAssertEqual(component.status(), working)
    }

    func testDamagedOverrideFallsBackAndMissingBundleDisablesLayer() throws {
        XCTAssertNil(component.status().directory)
        XCTAssertFalse(component.status().invalidOverride)
        try makeLayer(at: bundled)
        try makeLayer(at: layer)
        try component.install(from: layer)
        let installed = URL(fileURLWithPath: try XCTUnwrap(component.status().directory))
        try Data("bad JSON".utf8).write(to: installed.appendingPathComponent("MangoHud.x86_64.json"))
        XCTAssertTrue(component.status().invalidOverride)
        XCTAssertEqual(component.status().directory, bundled.path)
        try FileManager.default.removeItem(at: bundled.appendingPathComponent("libMangoHud.dylib"))
        XCTAssertEqual(component.status().source, "missing")
        XCTAssertNil(component.status().directory)
        try component.restore()
        XCTAssertFalse(component.status().invalidOverride)
    }
}
