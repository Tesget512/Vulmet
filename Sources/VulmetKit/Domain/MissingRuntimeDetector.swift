import Foundation

public struct DetectedMissingRuntime: Identifiable, Equatable, Hashable, Sendable {
    public let dllName: String
    public let verb: String
    public let reason: String

    public var id: String { "\(dllName.lowercased())->\(verb.lowercased())" }

    public init(dllName: String, verb: String, reason: String) {
        self.dllName = dllName
        self.verb = verb
        self.reason = reason
    }
}

public enum MissingRuntimeDetector {
    private enum MatchMode {
        case exact
        case prefix
        case stemOrUnderscore
    }

    private struct Rule {
        let pattern: String
        let mode: MatchMode
        let verb: String
        let reason: String

        func matches(stem: String) -> Bool {
            switch mode {
            case .exact:
                return stem == pattern
            case .prefix:
                return stem.hasPrefix(pattern)
            case .stemOrUnderscore:
                return stem == pattern || stem.hasPrefix(pattern + "_")
            }
        }
    }

    private static let rules: [Rule] = [
        Rule(pattern: "vcruntime140", mode: .stemOrUnderscore, verb: "vcrun2022", reason: "VC++ 2022 Runtime"),
        Rule(pattern: "msvcp140", mode: .stemOrUnderscore, verb: "vcrun2022", reason: "VC++ 2022 Runtime"),
        Rule(pattern: "mfc140", mode: .prefix, verb: "vcrun2022", reason: "MFC / VC++ 2022 Runtime"),
        Rule(pattern: "concrt140", mode: .stemOrUnderscore, verb: "vcrun2022", reason: "VC++ 2022 Runtime"),
        Rule(pattern: "vcomp140", mode: .stemOrUnderscore, verb: "vcrun2022", reason: "VC++ 2022 OpenMP"),
        Rule(pattern: "api-ms-win-crt", mode: .prefix, verb: "vcrun2022", reason: "Universal CRT / VC++ 2022 Runtime"),
        Rule(pattern: "mfc120", mode: .prefix, verb: "vcrun2013", reason: "VC++ 2013 Runtime"),
        Rule(pattern: "msvcr120", mode: .stemOrUnderscore, verb: "vcrun2013", reason: "VC++ 2013 Runtime"),
        Rule(pattern: "msvcp120", mode: .stemOrUnderscore, verb: "vcrun2013", reason: "VC++ 2013 Runtime"),
        Rule(pattern: "mfc100", mode: .prefix, verb: "vcrun2010", reason: "VC++ 2010 Runtime"),
        Rule(pattern: "msvcr100", mode: .stemOrUnderscore, verb: "vcrun2010", reason: "VC++ 2010 Runtime"),
        Rule(pattern: "d3dcompiler_47", mode: .exact, verb: "d3dcompiler_47", reason: "D3DCompiler 47"),
        Rule(pattern: "d3dcompiler_43", mode: .exact, verb: "d3dcompiler_43", reason: "D3DCompiler 43"),
        Rule(pattern: "d3dx9", mode: .stemOrUnderscore, verb: "d3dx9", reason: "DirectX 9 Runtime"),
        Rule(pattern: "d3dx10", mode: .stemOrUnderscore, verb: "d3dx11_43", reason: "DirectX 10 Runtime"),
        Rule(pattern: "d3dx11", mode: .stemOrUnderscore, verb: "d3dx11_43", reason: "DirectX 11 Runtime"),
        Rule(pattern: "xinput1_3", mode: .exact, verb: "xinput", reason: "XInput Controller Runtime"),
        Rule(pattern: "xinput1_4", mode: .exact, verb: "xinput", reason: "XInput Controller Runtime"),
        Rule(pattern: "xinput9_1_0", mode: .exact, verb: "xinput", reason: "XInput Controller Runtime"),
        Rule(pattern: "mfplat", mode: .exact, verb: "mf", reason: "Media Foundation"),
        Rule(pattern: "mfreadwrite", mode: .exact, verb: "mf", reason: "Media Foundation"),
        Rule(pattern: "riched20", mode: .exact, verb: "riched20", reason: "RichEdit 2.0"),
        Rule(pattern: "riched32", mode: .exact, verb: "riched20", reason: "RichEdit 2.0"),
        Rule(pattern: "gdiplus", mode: .exact, verb: "gdiplus", reason: "GDI+ Graphics"),
        Rule(pattern: "mscoree", mode: .exact, verb: "dotnet48", reason: ".NET Framework 4.8"),
    ]

    private static let tokenSeparators = CharacterSet.whitespacesAndNewlines
        .union(CharacterSet(charactersIn: "\"'()[],;:/\\=<>!?{}|`"))

    private static func isFailureLine(_ lowercasedLine: String) -> Bool {
        if lowercasedLine.contains("err:module:import_dll")
            || lowercasedLine.contains("import_dll")
            || lowercasedLine.contains("not found")
            || lowercasedLine.contains("failed to load")
            || lowercasedLine.contains("cannot open")
            || lowercasedLine.contains("can't open")
            || lowercasedLine.contains("0xc0000135")
            || lowercasedLine.contains("c0000135")
            || lowercasedLine.contains("missing")
            || lowercasedLine.contains("could not load")
            || lowercasedLine.contains("unable to load") {
            return true
        }
        if lowercasedLine.contains("err:module:") && lowercasedLine.contains("failed") {
            return true
        }
        if lowercasedLine.contains("loading library") && lowercasedLine.contains("failed") {
            return true
        }
        return false
    }

    public static func detect(in text: String) -> [DetectedMissingRuntime] {
        guard !text.isEmpty else { return [] }

        var results: [DetectedMissingRuntime] = []
        var seenIDs = Set<String>()

        for rawLine in text.components(separatedBy: .newlines) {
            let low = rawLine.lowercased()
            guard isFailureLine(low) else { continue }

            let rawTokens = low.components(separatedBy: tokenSeparators)
            for rawToken in rawTokens {
                let token = rawToken.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                guard !token.isEmpty, !token.hasSuffix(".exe") else { continue }

                let stem: String
                if token.hasSuffix(".dll") {
                    stem = String(token.dropLast(4))
                } else {
                    stem = token
                }
                guard !stem.isEmpty else { continue }

                for rule in rules where rule.matches(stem: stem) {
                    let concreteDLL = token.hasSuffix(".dll") ? token : "\(stem).dll"
                    let item = DetectedMissingRuntime(
                        dllName: concreteDLL,
                        verb: rule.verb,
                        reason: rule.reason
                    )
                    if seenIDs.insert(item.id).inserted {
                        results.append(item)
                    }
                    break
                }
            }
        }

        return results
    }

    public static func detectOnAbnormalExit(log: String, exitCode: Int32) -> [DetectedMissingRuntime] {
        guard exitCode != 0 else { return [] }
        return detect(in: log)
    }
}
