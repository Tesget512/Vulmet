import Darwin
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

    private struct RVAResolution {
        let fileOffset: UInt64
        let maxReadableBytes: UInt64
    }

    private protocol PEByteReader {
        var fileSize: UInt64 { get }
        func readBytes(at offset: UInt64, count: Int) -> Data?
    }

    private struct DataPEByteReader: PEByteReader {
        private let data: Data
        let fileSize: UInt64

        init(_ data: Data) {
            self.data = data
            self.fileSize = UInt64(data.count)
        }

        func readBytes(at offset: UInt64, count: Int) -> Data? {
            guard count > 0, offset < fileSize else { return nil }
            let available = fileSize - offset
            guard available >= UInt64(count) else { return nil }
            let start = data.startIndex + Int(offset)
            let end = start + count
            guard end <= data.endIndex else { return nil }
            return Data(data[start..<end])
        }
    }

    /// Bounded `FileHandle`/`pread` reader that avoids whole-file `mmap` (and `SIGBUS` on
    /// removable drives or multi-GB installers) while caching 4 KB pages for table scans.
    private final class BoundedFileHandlePEReader: PEByteReader {
        private static let maxSingleReadBytes = 256 * 1024
        private static let maxTotalBytesRead = 4 * 1024 * 1024
        private static let blockCacheSize = 4096

        private let handle: FileHandle
        let fileSize: UInt64
        private var totalBytesRead = 0
        private var cachedOffset: UInt64 = 0
        private var cachedData = Data()

        init(url: URL) throws {
            let handle = try FileHandle(forReadingFrom: url)
            do {
                let endOffset = try handle.seekToEnd()
                self.handle = handle
                self.fileSize = endOffset
            } catch {
                try? handle.close()
                throw error
            }
        }

        deinit {
            try? handle.close()
        }

        func readBytes(at offset: UInt64, count: Int) -> Data? {
            guard count > 0, count <= Self.maxSingleReadBytes else { return nil }
            guard offset < fileSize, offset <= UInt64(Int64.max) else { return nil }
            let available = fileSize - offset
            guard available >= UInt64(count) else { return nil }

            if !cachedData.isEmpty,
               offset >= cachedOffset,
               offset + UInt64(count) <= cachedOffset + UInt64(cachedData.count) {
                let relStart = Int(offset - cachedOffset)
                return Data(cachedData[relStart..<(relStart + count)])
            }

            let fetchLen = Int(min(
                UInt64(max(count, Self.blockCacheSize)),
                available,
                UInt64(Self.maxSingleReadBytes)
            ))
            guard totalBytesRead + fetchLen <= Self.maxTotalBytesRead else { return nil }

            let fd = handle.fileDescriptor
            guard fd >= 0 else { return nil }

            var buffer = [UInt8](repeating: 0, count: fetchLen)
            var bytesRead = 0
            while bytesRead < fetchLen {
                let n = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                    guard let base = rawBuf.baseAddress else { return -1 }
                    return Darwin.pread(
                        fd,
                        base.advanced(by: bytesRead),
                        fetchLen - bytesRead,
                        off_t(offset + UInt64(bytesRead))
                    )
                }
                if n > 0 {
                    bytesRead += n
                } else if n == 0 {
                    break
                } else {
                    if errno == EINTR { continue }
                    return nil
                }
            }
            guard bytesRead >= count else { return nil }
            totalBytesRead += bytesRead

            let fetched = Data(buffer[0..<bytesRead])
            if bytesRead <= 16_384 {
                cachedOffset = offset
                cachedData = fetched
            }
            return Data(buffer[0..<count])
        }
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
        try parseImportedDLLs(from: DataPEByteReader(data))
    }

    /// Parses the PE32 / PE32+ Import Directory (and Delay-Load Import Directory) from a file on disk
    /// using bounded `FileHandle`/`pread` reads without mapping the entire file into memory.
    public static func parseImportedDLLs(fromFileAt url: URL) throws -> (architecture: PEArchitecture, dlls: [String]) {
        let reader = try BoundedFileHandlePEReader(url: url)
        return try parseImportedDLLs(from: reader)
    }

    private static func parseImportedDLLs(from reader: PEByteReader) throws -> (architecture: PEArchitecture, dlls: [String]) {
        let fileSize = reader.fileSize
        guard fileSize >= 0x40,
              let dosHeader = reader.readBytes(at: 0, count: 0x40),
              dosHeader[0] == 0x4D,
              dosHeader[1] == 0x5A else {
            throw PEDependencyScanError.invalidPEHeader
        }

        let eLfanew = UInt64(readUInt32LE(dosHeader, at: 0x3C))
        guard eLfanew + 24 <= fileSize,
              let peAndCoff = reader.readBytes(at: eLfanew, count: 24) else {
            throw PEDependencyScanError.invalidPEHeader
        }
        guard peAndCoff[0] == 0x50, peAndCoff[1] == 0x45,
              peAndCoff[2] == 0x00, peAndCoff[3] == 0x00 else {
            throw PEDependencyScanError.invalidPEHeader
        }

        let numSections = Int(readUInt16LE(peAndCoff, at: 4 + 2))
        let sizeOpt = Int(readUInt16LE(peAndCoff, at: 4 + 16))
        let optOff = eLfanew + 24
        guard sizeOpt >= 2,
              optOff + UInt64(sizeOpt) <= fileSize,
              let optHeader = reader.readBytes(at: optOff, count: sizeOpt) else {
            throw PEDependencyScanError.invalidPEHeader
        }

        let magic = readUInt16LE(optHeader, at: 0)
        let arch: PEArchitecture
        let ddRelOff: Int
        let numRvaRelOff: Int
        let imageBase: UInt64?
        if magic == 0x10B {
            arch = .pe32
            numRvaRelOff = 92
            ddRelOff = 96
            imageBase = sizeOpt >= 32 ? UInt64(readUInt32LE(optHeader, at: 28)) : nil
        } else if magic == 0x20B {
            arch = .pe32Plus
            numRvaRelOff = 108
            ddRelOff = 112
            imageBase = sizeOpt >= 32 ? readUInt64LE(optHeader, at: 24) : nil
        } else {
            throw PEDependencyScanError.invalidPEHeader
        }

        let numRvaAndSizes: Int
        if numRvaRelOff + 4 <= sizeOpt {
            numRvaAndSizes = min(Int(readUInt32LE(optHeader, at: numRvaRelOff)), 16)
        } else {
            numRvaAndSizes = 0
        }

        let secOff = optOff + UInt64(sizeOpt)
        let cappedSections = min(numSections, 128)
        var sections: [PESection] = []
        if cappedSections > 0, secOff < fileSize {
            let readableSections = Int(min(UInt64(cappedSections), (fileSize - secOff) / 40))
            if readableSections > 0, let secTable = reader.readBytes(at: secOff, count: readableSections * 40) {
                sections.reserveCapacity(readableSections)
                for i in 0..<readableSections {
                    let soff = i * 40
                    let vs = readUInt32LE(secTable, at: soff + 8)
                    let va = readUInt32LE(secTable, at: soff + 12)
                    let rs = readUInt32LE(secTable, at: soff + 16)
                    let rp = readUInt32LE(secTable, at: soff + 20)
                    sections.append(PESection(virtualAddress: va, virtualSize: vs, rawPointer: rp, rawSize: rs))
                }
            }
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
        if numRvaAndSizes > 1, ddRelOff + 16 <= sizeOpt {
            let importRVA = readUInt32LE(optHeader, at: ddRelOff + 8)
            let importSize = readUInt32LE(optHeader, at: ddRelOff + 12)
            if importRVA != 0, importSize > 0,
               let importRes = resolveRVA(importRVA, sections: sections, fileSize: fileSize) {
                let maxDescriptors = min(1024, Int(importRes.maxReadableBytes / 20))
                for idx in 0..<maxDescriptors {
                    let descOffset = importRes.fileOffset + UInt64(idx) * 20
                    guard let desc = reader.readBytes(at: descOffset, count: 20) else { break }
                    let origFirstThunk = readUInt32LE(desc, at: 0)
                    let timeDateStamp = readUInt32LE(desc, at: 4)
                    let forwarderChain = readUInt32LE(desc, at: 8)
                    let nameRVA = readUInt32LE(desc, at: 12)
                    let firstThunk = readUInt32LE(desc, at: 16)
                    if origFirstThunk == 0 && timeDateStamp == 0 && forwarderChain == 0 && nameRVA == 0 && firstThunk == 0 {
                        break
                    }
                    if nameRVA != 0,
                       let nameRes = resolveRVA(nameRVA, sections: sections, fileSize: fileSize),
                       let name = readNullTerminatedASCII(from: reader, at: nameRes) {
                        appendDLL(name)
                    }
                }
            }
        }

        // DataDirectory[13]: Delay-Load Import Table (32-byte ImgDelayDescr records, szName RVA/VA at +4)
        if numRvaAndSizes > 13, ddRelOff + 112 <= sizeOpt {
            let delayRVA = readUInt32LE(optHeader, at: ddRelOff + 104)
            let delaySize = readUInt32LE(optHeader, at: ddRelOff + 108)
            if delayRVA != 0, delaySize > 0,
               let delayRes = resolveRVA(delayRVA, sections: sections, fileSize: fileSize) {
                let maxDescriptors = min(512, Int(delayRes.maxReadableBytes / 32))
                for idx in 0..<maxDescriptors {
                    let descOffset = delayRes.fileOffset + UInt64(idx) * 32
                    guard let desc = reader.readBytes(at: descOffset, count: 32) else { break }
                    let attrs = readUInt32LE(desc, at: 0)
                    let nameField = readUInt32LE(desc, at: 4)
                    let hmodField = readUInt32LE(desc, at: 8)
                    let iatField = readUInt32LE(desc, at: 12)
                    if attrs == 0 && nameField == 0 && hmodField == 0 && iatField == 0 {
                        break
                    }
                    let resolvedNameRVA: UInt32?
                    if (attrs & 1) != 0 {
                        // Delay-load v2: RVA format
                        resolvedNameRVA = nameField != 0 ? nameField : nil
                    } else if attrs == 0, nameField != 0, let imageBase {
                        // Delay-load v1: VA format (VA = ImageBase + RVA)
                        let va64 = UInt64(nameField)
                        if va64 >= imageBase {
                            let rva64 = va64 - imageBase
                            resolvedNameRVA = (rva64 > 0 && rva64 <= UInt64(UInt32.max)) ? UInt32(rva64) : nil
                        } else {
                            resolvedNameRVA = nil
                        }
                    } else {
                        resolvedNameRVA = nil
                    }
                    if let nameRVA = resolvedNameRVA,
                       let nameRes = resolveRVA(nameRVA, sections: sections, fileSize: fileSize),
                       let name = readNullTerminatedASCII(from: reader, at: nameRes) {
                        appendDLL(name)
                    }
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
        let parsed = try parseImportedDLLs(fromFileAt: exeURL)
        return buildReport(
            parsed: parsed,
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
        return buildReport(
            parsed: parsed,
            executablePath: executablePath,
            appDirectory: appDirectory,
            containerRoot: containerRoot
        )
    }

    private static func buildReport(
        parsed: (architecture: PEArchitecture, dlls: [String]),
        executablePath: String,
        appDirectory: String?,
        containerRoot: String?
    ) -> PEDependencyScanReport {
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
            var isSysWOW64Dir: ObjCBool = false
            let hasSysWOW64 = fm.fileExists(atPath: syswow64, isDirectory: &isSysWOW64Dir) && isSysWOW64Dir.boolValue
            switch parsed.architecture {
            case .pe32:
                if hasSysWOW64 {
                    // Standard 64-bit (WOW64) prefix: 32-bit DLLs live exclusively in syswow64.
                    // Never mix 64-bit system32 DLLs into a 32-bit PE scan.
                    collectDLLNames(in: syswow64)
                } else {
                    // Pure 32-bit (win32) prefix without syswow64.
                    collectDLLNames(in: system32)
                }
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

    private static func resolveRVA(_ rva: UInt32, sections: [PESection], fileSize: UInt64) -> RVAResolution? {
        let rva64 = UInt64(rva)
        for sec in sections {
            let va64 = UInt64(sec.virtualAddress)
            guard rva64 >= va64 else { continue }
            let delta = rva64 - va64
            // Reject BSS uninitialized tails (virtualSize > rawSize) that have no bytes on disk.
            let mappedSize: UInt64 = sec.virtualSize > 0
                ? min(UInt64(sec.virtualSize), UInt64(sec.rawSize))
                : UInt64(sec.rawSize)
            guard delta < mappedSize else { continue }
            let (fileOff, overflow) = UInt64(sec.rawPointer).addingReportingOverflow(delta)
            guard !overflow, fileOff < fileSize else { continue }
            let remainingInFile = fileSize - fileOff
            let remainingInSection = mappedSize - delta
            return RVAResolution(
                fileOffset: fileOff,
                maxReadableBytes: min(remainingInFile, remainingInSection)
            )
        }
        return nil
    }

    private static func readNullTerminatedASCII(
        from reader: PEByteReader,
        at resolution: RVAResolution,
        maxLength: Int = 260
    ) -> String? {
        let limit = Int(min(UInt64(maxLength), resolution.maxReadableBytes))
        guard limit > 0, let chunk = reader.readBytes(at: resolution.fileOffset, count: limit) else {
            return nil
        }
        var end = 0
        while end < chunk.count && chunk[end] != 0 {
            end += 1
        }
        guard end > 0 else { return nil }
        return String(bytes: chunk[0..<end], encoding: .ascii)
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    private static func readUInt64LE(_ data: Data, at offset: Int) -> UInt64 {
        let lo = UInt64(readUInt32LE(data, at: offset))
        let hi = UInt64(readUInt32LE(data, at: offset + 4))
        return lo | (hi << 32)
    }
}
