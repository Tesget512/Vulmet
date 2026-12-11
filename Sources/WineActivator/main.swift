import AppKit
import Foundation
import VulmetKit

func activateWineProcess(_ pid: pid_t) {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    application.activate(ignoringOtherApps: true)
    if let running = NSRunningApplication(processIdentifier: pid) {
        running.activate(options: [.activateAllWindows])
    }
}

do {
    let command = try WineActivatorCommand.parse(Array(CommandLine.arguments.dropFirst()))
    let process = Process()
    process.executableURL = URL(fileURLWithPath: command.wine)
    process.arguments = command.program
    var environment = ProcessInfo.processInfo.environment
    if let prefix = command.prefix {
        environment["WINEPREFIX"] = prefix
    }
    process.environment = environment
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.standardError
    process.standardInput = FileHandle.standardInput
    try process.run()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.35) {
        activateWineProcess(process.processIdentifier)
    }
    process.waitUntilExit()
    exit(process.terminationStatus)
} catch {
    FileHandle.standardError.write(
        Data("WineActivator: \(error)\n".utf8)
    )
    exit(64)
}
