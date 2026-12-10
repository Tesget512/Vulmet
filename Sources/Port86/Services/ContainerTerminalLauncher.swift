import AppKit
import Foundation
import Port86Kit

@MainActor
enum ContainerTerminalLauncher {
    static func open(_ launchScript: TerminalLaunchScript) async throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "vulmet-shell-\(UUID().uuidString.prefix(8)).command"
            )
        try launchScript.script.write(
            to: scriptURL,
            atomically: true,
            encoding: .utf8
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: scriptURL.path
        )

        let terminalURL = URL(
            fileURLWithPath: "/System/Applications/Utilities/Terminal.app"
        )
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true

        try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.open(
                [scriptURL],
                withApplicationAt: terminalURL,
                configuration: configuration
            ) { _, error in
                if let error {
                    try? FileManager.default.removeItem(at: scriptURL)
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }
}
