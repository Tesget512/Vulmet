import Foundation

public enum PEArchitecture: String, Codable, Equatable, Sendable {
    case pe32 = "PE32 (x86)"
    case pe32Plus = "PE32+ (x64)"
}

public struct PEDependencyRecommendation: Identifiable, Equatable, Sendable {
    public let dllName: String
    public let verb: String?
    public let titleZH: String
    public let titleEN: String
    public let detailZH: String
    public let detailEN: String
    public let isPresent: Bool
    public let isMediaAdvisory: Bool

    public var id: String { "\(dllName.lowercased())|\(verb ?? "advisory")" }

    public init(
        dllName: String,
        verb: String?,
        titleZH: String,
        titleEN: String,
        detailZH: String,
        detailEN: String,
        isPresent: Bool,
        isMediaAdvisory: Bool = false
    ) {
        self.dllName = dllName
        self.verb = verb
        self.titleZH = titleZH
        self.titleEN = titleEN
        self.detailZH = detailZH
        self.detailEN = detailEN
        self.isPresent = isPresent
        self.isMediaAdvisory = isMediaAdvisory
    }
}

public struct PEDependencyScanReport: Equatable, Sendable {
    public let executablePath: String
    public let architecture: PEArchitecture
    public let importedDLLs: [String]
    public let presentDLLs: [String]
    public let missingDLLs: [String]
    public let recommendations: [PEDependencyRecommendation]

    public init(
        executablePath: String,
        architecture: PEArchitecture,
        importedDLLs: [String],
        presentDLLs: [String],
        missingDLLs: [String],
        recommendations: [PEDependencyRecommendation]
    ) {
        self.executablePath = executablePath
        self.architecture = architecture
        self.importedDLLs = importedDLLs
        self.presentDLLs = presentDLLs
        self.missingDLLs = missingDLLs
        self.recommendations = recommendations
    }
}

public enum PEDependencyScanError: LocalizedError, Equatable {
    case fileNotFound(String)
    case invalidPEHeader

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let path):
            return "找不到目标可执行文件：\(path)"
        case .invalidPEHeader:
            return "文件不是有效的 Windows PE32 / PE32+ 可执行文件。"
        }
    }
}

/// Pure-Swift static PE32 / PE32+ Import Directory parser & missing runtime advisor.
public enum PEDependencyScanner {
    private struct PESection {
        let virtualAddress: UInt32
        let virtualSize: UInt32
        let rawPointer: UInt32
        let rawSize: UInt32
    }

    private struct MappingRule {
        let prefixes: [String]
        let verb: String?
        let titleZH: String
        let titleEN: String
        let detailZH: String
        let detailEN: String
        let isMediaAdvisory: Bool
    }

    private static let mappingRules: [MappingRule] = [
        MappingRule(
            prefixes: ["vcruntime140", "msvcp140", "concrt140", "vcomp140"],
            verb: "vcrun2022",
            titleZH: "Visual C++ 2015-2022 运行库 (vcrun2022)",
            titleEN: "Visual C++ 2015-2022 Runtime (vcrun2022)",
            detailZH: "现代 C++ 程序与多数 Unity / Unreal 游戏依赖的 MSVC 14.x 运行库。",
            detailEN: "MSVC 14.x runtime required by modern C++, Unity, and Unreal executables.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["msvcr120", "msvcp120"],
            verb: "vcrun2013",
            titleZH: "Visual C++ 2013 运行库 (vcrun2013)",
            titleEN: "Visual C++ 2013 Runtime (vcrun2013)",
            detailZH: "基于 VS2013 构建的程序依赖的运行库。",
            detailEN: "Runtime library required by VS2013-built executables.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["msvcr110", "msvcp110"],
            verb: "vcrun2012",
            titleZH: "Visual C++ 2012 运行库 (vcrun2012)",
            titleEN: "Visual C++ 2012 Runtime (vcrun2012)",
            detailZH: "基于 VS2012 构建的程序依赖的运行库。",
            detailEN: "Runtime library required by VS2012-built executables.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["msvcr100", "msvcp100"],
            verb: "vcrun2010",
            titleZH: "Visual C++ 2010 运行库 (vcrun2010)",
            titleEN: "Visual C++ 2010 Runtime (vcrun2010)",
            detailZH: "基于 VS2010 构建的经典程序依赖的运行库。",
            detailEN: "Runtime library required by VS2010-built executables.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["d3dx9_"],
            verb: "d3dx9",
            titleZH: "DirectX 9 扩展库 (d3dx9)",
            titleEN: "DirectX 9 Extensions (d3dx9)",
            detailZH: "Direct3D 9 游戏与工具常用的 d3dx9_xx 辅助库。",
            detailEN: "D3DX9 helper DLLs commonly required by Direct3D 9 titles.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["d3dx10_"],
            verb: "d3dx10",
            titleZH: "DirectX 10 扩展库 (d3dx10)",
            titleEN: "DirectX 10 Extensions (d3dx10)",
            detailZH: "Direct3D 10 游戏所需的 d3dx10 辅助库。",
            detailEN: "D3DX10 helper DLLs required by Direct3D 10 titles.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["d3dx11_"],
            verb: "d3dx11_43",
            titleZH: "DirectX 11 扩展库 (d3dx11_43)",
            titleEN: "DirectX 11 Extensions (d3dx11_43)",
            detailZH: "早期 Direct3D 11 游戏所需的 d3dx11_43 库。",
            detailEN: "D3DX11 helper library required by early Direct3D 11 games.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["d3dcompiler_47"],
            verb: "d3dcompiler_47",
            titleZH: "Direct3D Shader 编译器 (d3dcompiler_47)",
            titleEN: "Direct3D Shader Compiler (d3dcompiler_47)",
            detailZH: "用于实时编译 HLSL 着色器，缺失会导致启动黑屏或着色器报错。",
            detailEN: "Compiles HLSL shaders at runtime; missing DLLs can cause black screens or startup crashes.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["d3dcompiler_43"],
            verb: "d3dcompiler_43",
            titleZH: "Direct3D Shader 编译器 (d3dcompiler_43)",
            titleEN: "Direct3D Shader Compiler (d3dcompiler_43)",
            detailZH: "旧版 DX9/DX11 着色器编译组件。",
            detailEN: "Legacy DX9/DX11 shader compiler component.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["xaudio2_", "xactengine", "x3daudio", "xapofx"],
            verb: "xact",
            titleZH: "XAudio2 / XACT 音频组件 (xact)",
            titleEN: "XAudio2 / XACT Audio (xact)",
            detailZH: "修复游戏无声、音效卡顿或音频引擎初始化失败。",
            detailEN: "Fixes missing audio, crackling sound, or XAudio2/XACT initialization failures.",
            isMediaAdvisory: false
        ),
        MappingRule(
            prefixes: ["mfplat", "mfreadwrite", "mf.dll", "evr.dll"],
            verb: nil,
            titleZH: "Windows Media Foundation 媒体组件提示",
            titleEN: "Windows Media Foundation Media Advisory",
            detailZH: "程序导入了 mfplat / Media Foundation 视频解码接口。请确认所选 Wine 引擎包含 GStreamer，或在容器中按需补充媒体组件。",
            detailEN: "Executable imports Media Foundation video APIs (mfplat). Ensure your Wine engine includes GStreamer or install media components if cutscenes fail.",
            isMediaAdvisory: true
        ),
    ]

    private static let coreWindowsBuiltinDLLs: Set<String> = [
        "kernel32.dll", "kernelbase.dll", "ntdll.dll", "user32.dll", "gdi32.dll",
        "advapi32.dll", "shell32.dll", "ole32.dll", "oleaut32.dll", "comctl32.dll",
        "comdlg32.dll", "shlwapi.dll", "shcore.dll", "version.dll", "winmm.dll",
        "ws2_32.dll", "wsock32.dll", "iphlpapi.dll", "winhttp.dll", "wininet.dll",
        "crypt32.dll", "bcrypt.dll", "secur32.dll", "imm32.dll", "uxtheme.dll",
        "dwmapi.dll", "psapi.dll", "dbghelp.dll", "setupapi.dll", "cfgmgr32.dll",
        "rpcrt4.dll", "msvcrt.dll", "ucrtbase.dll", "opengl32.dll", "dxgi.dll",
        "d3d9.dll", "d3d10.dll", "d3d11.dll", "d3d12.dll", "dsound.dll",
        "dinput8.dll", "hid.dll", "xinput1_3.dll", "xinput1_4.dll", "xinput9_1_0.dll",
        "avrt.dll", "powrprof.dll", "netapi32.dll", "userenv.dll", "wtsapi32.dll",
        "usp10.dll", "dwrite.dll", "d2d1.dll", "msimg32.dll", "glu32.dll",
    ]

    /// Parses the PE32 / PE32+ Import Directory (and optional Delay-Load Import Directory) from raw bytes.
    public static func parseImportedDLLs(from data: Data) throws -> (architecture: PEArchitecture, dlls: [String]) {
        guard data.count >= 0x40, data[0] == 0x4D, data[1] == 0x5A else {
            throw PEDependencyScanError.invalidPEHeader
        }
        let eLfanew = Int(readUInt32LE(data, at: 0x3C))
        guard eLfanew >= 0, eLfanew + 24 <= data.count else {
            throw PEDependencyScanError.invalidPEHeader
        }
        guard data[eLfanew] == 0x50, data[eLfanew + 1] == 0x45,
              data[eLfanew + 2] == 0x00, data[eLfanew + 3] == 0x00 else {
            throw PEDependencyScanError.invalidPEHeader
        }

        let coffOff = eLfanew + 4
        let numSections = Int(readUInt16LE(data, at: coffOff + 2))
        let sizeOpt = Int(readUInt16LE(data, at: coffOff + 16))
        let optOff = coffOff + 20
        guard sizeOpt >= 2, optOff + sizeOpt <= data.count else {
            throw PEDependencyScanError.invalidPEHeader
        }

        let magic = readUInt16LE(data, at: optOff)
        let arch: PEArchitecture
        let ddOff: Int
        let numRvaOffset: Int
        if magic == 0x10B {
            arch = .pe32
            numRvaOffset = optOff + 92
            ddOff = optOff + 96
        } else if magic == 0x20B {
            arch = .pe32Plus
            numRvaOffset = optOff + 108
            ddOff = optOff + 112
        } else {
            throw PEDependencyScanError.invalidPEHeader
        }

        let numRvaAndSizes: Int
        if numRvaOffset + 4 <= optOff + sizeOpt {
            numRvaAndSizes = min(Int(readUInt32LE(data, at: numRvaOffset)), 16)
        } else {
            numRvaAndSizes = 0
        }

        let secOff = optOff + sizeOpt
        var sections: [PESection] = []
        sections.reserveCapacity(min(numSections, 128))
        for i in 0..<min(numSections, 128) {
            let soff = secOff + i * 40
            guard soff + 40 <= data.count else { break }
            let vs = readUInt32LE(data, at: soff + 8)
            let va = readUInt32LE(data, at: soff + 12)
            let rs = readUInt32LE(data, at: soff + 16)
            let rp = readUInt32LE(data, at: soff + 20)
            sections.append(PESection(virtualAddress: va, virtualSize: vs, rawPointer: rp, rawSize: rs))
        }

        var dlls: [String] = []
        var seen = Set<String>()

        func appendDLL(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 260 else { return }
            let lower = trimmed.lowercased()
            if seen.insert(lower).inserted {
                dlls.append(trimmed)
            }
        }

        // DataDirectory[1]: Import Table (20-byte IMAGE_IMPORT_DESCRIPTOR records, Name RVA at +12)
        if numRvaAndSizes > 1, ddOff + 16 <= optOff + sizeOpt {
            let importRVA = readUInt32LE(data, at: ddOff + 8)
            let importSize = readUInt32LE(data, at: ddOff + 12)
            if importRVA != 0, importSize > 0, let importOff = rvaToOffset(importRVA, sections: sections) {
                var cursor = importOff
                var guardCount = 0
                while cursor + 20 <= data.count && guardCount < 1024 {
                    guardCount += 1
                    let origFirstThunk = readUInt32LE(data, at: cursor)
                    let timeDateStamp = readUInt32LE(data, at: cursor + 4)
                    let forwarderChain = readUInt32LE(data, at: cursor + 8)
                    let nameRVA = readUInt32LE(data, at: cursor + 12)
                    let firstThunk = readUInt32LE(data, at: cursor + 16)
                    if origFirstThunk == 0 && timeDateStamp == 0 && forwarderChain == 0 && nameRVA == 0 && firstThunk == 0 {
                        break
                    }
                    if nameRVA != 0,
                       let nameOff = rvaToOffset(nameRVA, sections: sections),
                       let name = readNullTerminatedASCII(data, at: nameOff) {
                        appendDLL(name)
                    }
                    cursor += 20
                }
            }
        }

        // DataDirectory[13]: Delay-Load Import Table (32-byte ImgDelayDescr records, szName RVA at +4)
        if numRvaAndSizes > 13, ddOff + 112 <= optOff + sizeOpt {
            let delayRVA = readUInt32LE(data, at: ddOff + 104)
            let delaySize = readUInt32LE(data, at: ddOff + 108)
            if delayRVA != 0, delaySize > 0, let delayOff = rvaToOffset(delayRVA, sections: sections) {
                var cursor = delayOff
                var guardCount = 0
                while cursor + 32 <= data.count && guardCount < 512 {
                    guardCount += 1
                    let attrs = readUInt32LE(data, at: cursor)
                    let nameRVA = readUInt32LE(data, at: cursor + 4)
                    let hmodRVA = readUInt32LE(data, at: cursor + 8)
                    let iatRVA = readUInt32LE(data, at: cursor + 12)
                    if attrs == 0 && nameRVA == 0 && hmodRVA == 0 && iatRVA == 0 {
                        break
                    }
                    if (attrs & 1) != 0,
                       nameRVA != 0,
                       let nameOff = rvaToOffset(nameRVA, sections: sections),
                       let name = readNullTerminatedASCII(data, at: nameOff) {
                        appendDLL(name)
                    }
                    cursor += 32
                }
            }
        }

        return (arch, dlls)
    }

    /// Scans an executable on disk against a Wine container's `system32` / `syswow64` and app-local directory.
    public static func scan(
        executablePath: String,
        containerRoot: String?
    ) throws -> PEDependencyScanReport {
        let fm = FileManager.default
        let exeURL = URL(fileURLWithPath: executablePath).standardizedFileURL
        guard fm.fileExists(atPath: exeURL.path) else {
            throw PEDependencyScanError.fileNotFound(exeURL.path)
        }
        let data = try Data(contentsOf: exeURL, options: [.mappedIfSafe])
        return try scanData(
            data,
            executablePath: exeURL.path,
            appDirectory: exeURL.deletingLastPathComponent().path,
            containerRoot: containerRoot
        )
    }

    public static func scanData(
        _ data: Data,
        executablePath: String,
        appDirectory: String? = nil,
        containerRoot: String?
    ) throws -> PEDependencyScanReport {
        let parsed = try parseImportedDLLs(from: data)
        let fm = FileManager.default

        var availableDLLs = Set<String>()
        func collectDLLNames(in dirPath: String) {
            guard let entries = try? fm.contentsOfDirectory(atPath: dirPath) else { return }
            for entry in entries where entry.lowercased().hasSuffix(".dll") {
                availableDLLs.insert(entry.lowercased())
            }
        }

        if let appDir = appDirectory, !appDir.isEmpty {
            collectDLLNames(in: appDir)
        }
        if let root = containerRoot?.trimmingCharacters(in: .whitespacesAndNewlines), !root.isEmpty {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            let system32 = rootURL.appendingPathComponent("drive_c/windows/system32").path
            let syswow64 = rootURL.appendingPathComponent("drive_c/windows/syswow64").path
            switch parsed.architecture {
            case .pe32:
                collectDLLNames(in: syswow64)
                collectDLLNames(in: system32)
            case .pe32Plus:
                collectDLLNames(in: system32)
            }
        }

        var present: [String] = []
        var missing: [String] = []
        var recommendations: [PEDependencyRecommendation] = []
        var seenRecommendationKeys = Set<String>()

        for dll in parsed.dlls {
            let lower = dll.lowercased()
            let isApiSet = lower.hasPrefix("api-ms-win-") || lower.hasPrefix("ext-ms-win-")
            let isOnDisk = availableDLLs.contains(lower)
            let isCoreBuiltin = isApiSet || coreWindowsBuiltinDLLs.contains(lower)

            if let rule = matchingRule(for: lower) {
                let isSatisfied = isOnDisk && !rule.isMediaAdvisory
                if isOnDisk {
                    present.append(dll)
                } else {
                    missing.append(dll)
                }
                let dedupKey = rule.verb ?? "media-\(rule.titleEN)"
                if (!isSatisfied || rule.isMediaAdvisory) && seenRecommendationKeys.insert(dedupKey).inserted {
                    recommendations.append(PEDependencyRecommendation(
                        dllName: dll,
                        verb: rule.verb,
                        titleZH: rule.titleZH,
                        titleEN: rule.titleEN,
                        detailZH: rule.detailZH,
                        detailEN: rule.detailEN,
                        isPresent: isOnDisk,
                        isMediaAdvisory: rule.isMediaAdvisory
                    ))
                }
            } else if isOnDisk || isCoreBuiltin {
                present.append(dll)
            } else {
                missing.append(dll)
            }
        }

        return PEDependencyScanReport(
            executablePath: executablePath,
            architecture: parsed.architecture,
            importedDLLs: parsed.dlls,
            presentDLLs: present,
            missingDLLs: missing,
            recommendations: recommendations
        )
    }

    private static func matchingRule(for lowerDLL: String) -> MappingRule? {
        for rule in mappingRules {
            for prefix in rule.prefixes {
                if lowerDLL.hasPrefix(prefix) || lowerDLL == prefix {
                    return rule
                }
            }
        }
        return nil
    }

    private static func rvaToOffset(_ rva: UInt32, sections: [PESection]) -> Int? {
        for sec in sections {
            let span = max(sec.virtualSize, sec.rawSize)
            if rva >= sec.virtualAddress && rva < sec.virtualAddress &+ span {
                return Int(sec.rawPointer) + Int(rva - sec.virtualAddress)
            }
        }
        return nil
    }

    private static func readNullTerminatedASCII(_ data: Data, at offset: Int, maxLength: Int = 260) -> String? {
        guard offset >= 0, offset < data.count else { return nil }
        var end = offset
        let limit = min(data.count, offset + maxLength)
        while end < limit && data[end] != 0 {
            end += 1
        }
        guard end > offset else { return nil }
        return String(bytes: data[offset..<end], encoding: .ascii)
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
