import Foundation

public struct TerminalLaunchScript: Equatable, Sendable {
    public let containerName: String
    public let prefixPath: String
    public let wineRoot: String
    public let runtimePath: String?
    public let cliPath: String
    public let crossoverBottle: String?
    public let frameworksDir: String?

    public init(
        containerName: String,
        prefixPath: String,
        wineRoot: String,
        runtimePath: String?,
        cliPath: String = "",
        crossoverBottle: String? = nil,
        frameworksDir: String? = nil
    ) {
        self.containerName = containerName
        self.prefixPath = prefixPath
        self.wineRoot = wineRoot
        self.runtimePath = runtimePath
        self.cliPath = cliPath
        self.crossoverBottle = crossoverBottle
        self.frameworksDir = frameworksDir
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    public var script: String {
        let root = URL(fileURLWithPath: wineRoot)
        let wineBin = root.appendingPathComponent("bin").path
        let wineLib = root.appendingPathComponent("lib").path
        let wineUnixLib = root.appendingPathComponent("lib/wine/x86_64-unix").path
        let wineDll = root.appendingPathComponent("lib/wine").path
        let driveC = URL(fileURLWithPath: prefixPath)
            .appendingPathComponent("drive_c")
            .path

        var dyldParts = [wineUnixLib, wineLib]
        if let fw = frameworksDir, !fw.isEmpty {
            let wineLib64Unix = root.appendingPathComponent("lib64/wine/x86_64-unix").path
            let wineLib64 = root.appendingPathComponent("lib64").path
            dyldParts = [wineLib64Unix, wineLib64, wineUnixLib, wineLib, fw]
        }
        let dyldExpr = dyldParts.joined(separator: ":")

        var exports = [
            "export WINEPREFIX=\(Self.shellQuote(prefixPath))",
            "export PATH=\(Self.shellQuote(wineBin)):\"$PATH\"",
            "export DYLD_FALLBACK_LIBRARY_PATH=\(Self.shellQuote(dyldExpr)):\"${DYLD_FALLBACK_LIBRARY_PATH:-}\"",
        ]

        if let crossoverBottle, !crossoverBottle.isEmpty {
            let bottleParent = URL(fileURLWithPath: prefixPath)
                .deletingLastPathComponent()
                .path
            exports.append("export CX_BOTTLE=\(Self.shellQuote(crossoverBottle))")
            exports.append("export CX_BOTTLE_PATH=\(Self.shellQuote(bottleParent))")
        }

        if let runtimePath, !runtimePath.isEmpty {
            exports.append("export GPTK_X86_RUNTIME_DIR=\(Self.shellQuote(runtimePath))")
            exports.append(
                "export WINEDLLPATH=\(Self.shellQuote("\(runtimePath):\(wineDll)"))"
            )
        }

        let invocation: String
        let trimmedCLI = cliPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedCLI.isEmpty {
            if let crossoverBottle, !crossoverBottle.isEmpty {
                invocation = "/usr/bin/python3 \(Self.shellQuote(trimmedCLI)) run --crossover \(Self.shellQuote(crossoverBottle)) --backend d3dmetal --interactive -- cmd"
            } else {
                invocation = "/usr/bin/python3 \(Self.shellQuote(trimmedCLI)) run --wine \(Self.shellQuote(wineRoot)) --prefix \(Self.shellQuote(prefixPath)) --backend d3dmetal --interactive -- cmd"
            }
        } else if let crossoverBottle, !crossoverBottle.isEmpty {
            let cxWine = root.appendingPathComponent("bin/wine").path
            invocation = "\(Self.shellQuote(cxWine)) --bottle \(Self.shellQuote(crossoverBottle)) cmd"
        } else {
            let builtinOverrides = WineLaunchEnvironment.wineModeDefaultOverrides
                .map { "\($0.dll)=\($0.mode)" }
                .joined(separator: ";")
            exports.append("export WINEDLLOVERRIDES=\(Self.shellQuote(builtinOverrides))")
            let directWine = root.appendingPathComponent("bin/wine").path
            invocation = "\(Self.shellQuote(directWine)) cmd"
        }

        return """
        #!/bin/zsh
        \(exports.joined(separator: "\n"))
        cd \(Self.shellQuote(driveC)) 2>/dev/null || cd \(Self.shellQuote(prefixPath))
        clear
        printf '%s\n' \(Self.shellQuote("=== Port86 Container: \(containerName) ==="))
        printf 'WINEPREFIX=%s\n' "$WINEPREFIX"
        printf 'Wine: %s\n' "$(command -v wine || echo not found)"
        printf '%s\n' 'Wine tools: winecfg | regedit | taskmgr | winetricks | wineconsole cmd'
        rm -f "$0"
        exec \(invocation)

        """
    }
}
