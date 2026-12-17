import CryptoKit
import Foundation

public struct IsolatedAccelVKRuntimeResult: Equatable, Sendable {
    public let wineRoot: String
    public let frameworksDir: String?
    public let wineBinary: String
    public let cacheDir: String

    public init(wineRoot: String, frameworksDir: String?, wineBinary: String, cacheDir: String) {
        self.wineRoot = wineRoot
        self.frameworksDir = frameworksDir
        self.wineBinary = wineBinary
        self.cacheDir = cacheDir
    }
}

private struct IsolatedRuntimeStampV2: Codable {
    let sourceWineRoot: String
    let sourceFrameworksDir: String?
    let accelvkDir: String
    let accelvkLibMTime: Int
    let radeonLibMTime: Int?
    let radeonLibSize: UInt64?
    let schemaVersion: Int
}

private struct IsolatedNVKRuntimeStamp: Codable {
    let sourceWineRoot: String
    let sourceFrameworksDir: String?
    let nvkProviderDir: String
    let entryLibMTime: Int
    let rendererLibMTime: Int
    let rendererLibSize: UInt64
    let schemaVersion: Int
}

public enum IsolatedAccelVKRuntimeBuilder {
    public static func prepare(
        sourceWineRoot: String,
        sourceRunner: String,
        sourceFrameworksDir: String?,
        accelVKDir: String,
        cacheBaseDir: URL
    ) throws -> IsolatedAccelVKRuntimeResult {
        let fm = FileManager.default
        let accelLib = URL(fileURLWithPath: accelVKDir).appendingPathComponent("libvulkan.1.dylib")
        guard fm.fileExists(atPath: accelLib.path) else {
            throw NSError(domain: "VulmetAccelVK", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "AccelVK 缺少 libvulkan.1.dylib：\(accelLib.path)"
            ])
        }
        let libMTime = Int(((try? fm.attributesOfItem(atPath: accelLib.path)[.modificationDate] as? Date)?.timeIntervalSince1970) ?? 0)
        let radeonLib = URL(fileURLWithPath: accelVKDir).appendingPathComponent("libvulkan_radeon.dylib")
        let radeonAttrs = try? fm.attributesOfItem(atPath: radeonLib.path)
        let radeonMTime = Int(((radeonAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970) ?? 0)
        let radeonSize = (radeonAttrs?[.size] as? NSNumber)?.uint64Value ?? 0

        let keyStr = "\(sourceWineRoot)|\(sourceFrameworksDir ?? "")|\(accelVKDir)|v2"
        let keyHash = SHA256.hash(data: Data(keyStr.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let cacheRoot = cacheBaseDir.appendingPathComponent("AccelVK-\(keyHash)", isDirectory: true)
        let newStampURL = cacheRoot.appendingPathComponent(".vulmet-accelvk-runtime.json")
        // Legacy compatibility: reuse cached CoW runtime stamp written before the Vulmet rename.
        let legacyStampURL = cacheRoot.appendingPathComponent(".port86-accelvk-runtime.json")
        let stampURL = fm.fileExists(atPath: newStampURL.path) ? newStampURL : legacyStampURL

        let desiredStamp = IsolatedRuntimeStampV2(
            sourceWineRoot: sourceWineRoot,
            sourceFrameworksDir: sourceFrameworksDir,
            accelvkDir: accelVKDir,
            accelvkLibMTime: libMTime,
            radeonLibMTime: radeonMTime,
            radeonLibSize: radeonSize,
            schemaVersion: 3
        )

        let srcWineURL = URL(fileURLWithPath: sourceWineRoot, isDirectory: true).standardizedFileURL
        let srcFWURL = sourceFrameworksDir.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
        let cloneParentPackage: Bool
        let sourceCopyRoot: URL
        let relWineSubpath: String
        let relFWSubpath: String?

        if let fw = srcFWURL, fw.deletingLastPathComponent() == srcWineURL.deletingLastPathComponent() {
            cloneParentPackage = true
            sourceCopyRoot = srcWineURL.deletingLastPathComponent()
            relWineSubpath = srcWineURL.lastPathComponent
            relFWSubpath = fw.lastPathComponent
        } else {
            cloneParentPackage = false
            sourceCopyRoot = srcWineURL
            relWineSubpath = ""
            relFWSubpath = nil
        }

        let clonedBase = cacheRoot.appendingPathComponent("runtime", isDirectory: true)
        let clonedWineRoot = relWineSubpath.isEmpty ? clonedBase : clonedBase.appendingPathComponent(relWineSubpath, isDirectory: true)
        let clonedFWDir: URL?
        if let relFW = relFWSubpath {
            clonedFWDir = clonedBase.appendingPathComponent(relFW, isDirectory: true)
        } else if srcFWURL != nil {
            clonedFWDir = cacheRoot.appendingPathComponent("frameworks", isDirectory: true)
        } else {
            clonedFWDir = nil
        }

        let runnerName = URL(fileURLWithPath: sourceRunner).lastPathComponent
        let expectedRunner = clonedWineRoot.appendingPathComponent("bin/\(runnerName)").path
        if let data = try? Data(contentsOf: stampURL),
           let existing = try? JSONDecoder().decode(IsolatedRuntimeStampV2.self, from: data),
           existing.sourceWineRoot == desiredStamp.sourceWineRoot,
           existing.sourceFrameworksDir == desiredStamp.sourceFrameworksDir,
           existing.accelvkDir == desiredStamp.accelvkDir,
           existing.accelvkLibMTime == desiredStamp.accelvkLibMTime,
           existing.radeonLibMTime == desiredStamp.radeonLibMTime,
           existing.radeonLibSize == desiredStamp.radeonLibSize,
           existing.schemaVersion == desiredStamp.schemaVersion,
           fm.isExecutableFile(atPath: expectedRunner),
           fm.fileExists(atPath: clonedWineRoot.appendingPathComponent("lib/libMoltenVK.dylib").path),
           fm.fileExists(atPath: clonedWineRoot.appendingPathComponent("lib64/libMoltenVK.dylib").path) {
            return IsolatedAccelVKRuntimeResult(
                wineRoot: clonedWineRoot.path,
                frameworksDir: clonedFWDir?.path,
                wineBinary: expectedRunner,
                cacheDir: cacheRoot.path
            )
        }

        try fm.createDirectory(at: cacheBaseDir, withIntermediateDirectories: true)
        let tmpStage = cacheBaseDir.appendingPathComponent("AccelVK-\(keyHash).tmp-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try fm.createDirectory(at: tmpStage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpStage) }

        func cowCopy(from src: URL, to dst: URL) throws {
            let runCP: ([String]) -> Int32 = { args in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/cp")
                p.arguments = args
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                do {
                    try p.run()
                    p.waitUntilExit()
                    return p.terminationStatus
                } catch {
                    return 1
                }
            }
            var code = runCP(["-cR", src.path, dst.path])
            if code != 0 {
                try? fm.removeItem(at: dst)
                code = runCP(["-R", src.path, dst.path])
            }
            if code != 0 {
                throw NSError(domain: "VulmetAccelVK", code: Int(code), userInfo: [
                    NSLocalizedDescriptionKey: "克隆隔离 Wine 运行时失败 (cp exit \(code))"
                ])
            }
        }

        let stageRuntime = tmpStage.appendingPathComponent("runtime", isDirectory: true)
        try cowCopy(from: sourceCopyRoot, to: stageRuntime)
        if !cloneParentPackage, let fw = srcFWURL {
            try cowCopy(from: fw, to: tmpStage.appendingPathComponent("frameworks", isDirectory: true))
        }

        let stageWineRoot = relWineSubpath.isEmpty ? stageRuntime : stageRuntime.appendingPathComponent(relWineSubpath, isDirectory: true)
        let stageFWDir: URL?
        if let relFW = relFWSubpath {
            stageFWDir = stageRuntime.appendingPathComponent(relFW, isDirectory: true)
        } else if srcFWURL != nil {
            stageFWDir = tmpStage.appendingPathComponent("frameworks", isDirectory: true)
        } else {
            stageFWDir = nil
        }

        func purgeVulkanArtifacts(in dir: URL) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
            for item in items {
                let name = item.lastPathComponent
                if name.hasPrefix("libMoltenVK") || name.hasPrefix("libvulkan") || name == "apple_gptk" {
                    try? fm.removeItem(at: item)
                }
            }
        }

        let libDir = stageWineRoot.appendingPathComponent("lib", isDirectory: true)
        let lib64Dir = stageWineRoot.appendingPathComponent("lib64", isDirectory: true)
        try fm.createDirectory(at: libDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: lib64Dir, withIntermediateDirectories: true)

        purgeVulkanArtifacts(in: libDir)
        purgeVulkanArtifacts(in: lib64Dir)
        purgeVulkanArtifacts(in: libDir.appendingPathComponent("wine/x86_64-unix", isDirectory: true))
        purgeVulkanArtifacts(in: lib64Dir.appendingPathComponent("wine/x86_64-unix", isDirectory: true))

        var symlinkTargetDirs: [URL] = [libDir, lib64Dir]

        if let stageFWDir, fm.fileExists(atPath: stageFWDir.path) {
            purgeVulkanArtifacts(in: stageFWDir)
            try? fm.removeItem(at: stageFWDir.appendingPathComponent("renderer/apple_gptk", isDirectory: true))
            try? fm.removeItem(at: stageFWDir.appendingPathComponent("GStreamer.framework/Versions/1.0/lib/libMoltenVK.dylib"))
            symlinkTargetDirs.append(stageFWDir)

            let mvkCX = stageFWDir.appendingPathComponent("moltenvkcx", isDirectory: true)
            if fm.fileExists(atPath: mvkCX.path) {
                purgeVulkanArtifacts(in: mvkCX)
                symlinkTargetDirs.append(mvkCX)
            }
        }

        let symlinkNames = ["libMoltenVK.dylib", "libvulkan.1.dylib", "libvulkan.dylib"]
        for targetDir in symlinkTargetDirs {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            for linkName in symlinkNames {
                let linkURL = targetDir.appendingPathComponent(linkName)
                try? fm.removeItem(at: linkURL)
                try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: accelLib.path)
            }
        }

        let stampData = try JSONEncoder().encode(desiredStamp)
        try stampData.write(to: tmpStage.appendingPathComponent(".vulmet-accelvk-runtime.json"), options: .atomic)

        try? fm.removeItem(at: cacheRoot)
        try fm.moveItem(at: tmpStage, to: cacheRoot)

        return IsolatedAccelVKRuntimeResult(
            wineRoot: clonedWineRoot.path,
            frameworksDir: clonedFWDir?.path,
            wineBinary: expectedRunner,
            cacheDir: cacheRoot.path
        )
    }

    /// Creates a CoW-cloned isolated Wine runtime for NVIDIA NVK where every `libMoltenVK.dylib` /
    /// `libvulkan*.dylib` lookup inside the Wine tree & Frameworks resolves to `<nvkProviderDir>/lib/libnvk_wine.dylib`.
    /// Eliminates any possibility of WineCX (`win32u.so`) or Gcenx silently falling back to bundled MoltenVK.
    public static func prepareForNVK(
        sourceWineRoot: String,
        sourceRunner: String,
        sourceFrameworksDir: String?,
        nvkProviderDir: String,
        cacheBaseDir: URL
    ) throws -> IsolatedAccelVKRuntimeResult {
        let fm = FileManager.default
        let providerURL = URL(fileURLWithPath: nvkProviderDir, isDirectory: true)
        let entryLib = providerURL.appendingPathComponent("lib/libnvk_wine.dylib")
        let rendererLib = providerURL.appendingPathComponent("lib/libnvk_renderer.dylib")
        guard fm.fileExists(atPath: entryLib.path) else {
            throw NSError(domain: "VulmetNVIDIANVK", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "NVIDIA NVK 缺少 lib/libnvk_wine.dylib：\(entryLib.path)"
            ])
        }
        guard fm.fileExists(atPath: rendererLib.path) else {
            throw NSError(domain: "VulmetNVIDIANVK", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "NVIDIA NVK 缺少 lib/libnvk_renderer.dylib：\(rendererLib.path)"
            ])
        }

        let entryMTime = Int(((try? fm.attributesOfItem(atPath: entryLib.path)[.modificationDate] as? Date)?.timeIntervalSince1970) ?? 0)
        let rendererAttrs = try? fm.attributesOfItem(atPath: rendererLib.path)
        let rendererMTime = Int(((rendererAttrs?[.modificationDate] as? Date)?.timeIntervalSince1970) ?? 0)
        let rendererSize = (rendererAttrs?[.size] as? NSNumber)?.uint64Value ?? 0

        let keyStr = "\(sourceWineRoot)|\(sourceFrameworksDir ?? "")|\(nvkProviderDir)|nvk-v1"
        let keyHash = SHA256.hash(data: Data(keyStr.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let cacheRoot = cacheBaseDir.appendingPathComponent("NVK-\(keyHash)", isDirectory: true)
        let stampURL = cacheRoot.appendingPathComponent(".vulmet-nvk-runtime.json")

        let desiredStamp = IsolatedNVKRuntimeStamp(
            sourceWineRoot: sourceWineRoot,
            sourceFrameworksDir: sourceFrameworksDir,
            nvkProviderDir: nvkProviderDir,
            entryLibMTime: entryMTime,
            rendererLibMTime: rendererMTime,
            rendererLibSize: rendererSize,
            schemaVersion: 1
        )

        let srcWineURL = URL(fileURLWithPath: sourceWineRoot, isDirectory: true).standardizedFileURL
        let srcFWURL = sourceFrameworksDir.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
        let cloneParentPackage: Bool
        let sourceCopyRoot: URL
        let relWineSubpath: String
        let relFWSubpath: String?

        if let fw = srcFWURL, fw.deletingLastPathComponent() == srcWineURL.deletingLastPathComponent() {
            cloneParentPackage = true
            sourceCopyRoot = srcWineURL.deletingLastPathComponent()
            relWineSubpath = srcWineURL.lastPathComponent
            relFWSubpath = fw.lastPathComponent
        } else {
            cloneParentPackage = false
            sourceCopyRoot = srcWineURL
            relWineSubpath = ""
            relFWSubpath = nil
        }

        let clonedBase = cacheRoot.appendingPathComponent("runtime", isDirectory: true)
        let clonedWineRoot = relWineSubpath.isEmpty ? clonedBase : clonedBase.appendingPathComponent(relWineSubpath, isDirectory: true)
        let clonedFWDir: URL?
        if let relFW = relFWSubpath {
            clonedFWDir = clonedBase.appendingPathComponent(relFW, isDirectory: true)
        } else if srcFWURL != nil {
            clonedFWDir = cacheRoot.appendingPathComponent("frameworks", isDirectory: true)
        } else {
            clonedFWDir = nil
        }

        let runnerName = URL(fileURLWithPath: sourceRunner).lastPathComponent
        let expectedRunner = clonedWineRoot.appendingPathComponent("bin/\(runnerName)").path
        if let data = try? Data(contentsOf: stampURL),
           let existing = try? JSONDecoder().decode(IsolatedNVKRuntimeStamp.self, from: data),
           existing.sourceWineRoot == desiredStamp.sourceWineRoot,
           existing.sourceFrameworksDir == desiredStamp.sourceFrameworksDir,
           existing.nvkProviderDir == desiredStamp.nvkProviderDir,
           existing.entryLibMTime == desiredStamp.entryLibMTime,
           existing.rendererLibMTime == desiredStamp.rendererLibMTime,
           existing.rendererLibSize == desiredStamp.rendererLibSize,
           existing.schemaVersion == desiredStamp.schemaVersion,
           fm.isExecutableFile(atPath: expectedRunner),
           fm.fileExists(atPath: clonedWineRoot.appendingPathComponent("lib/libMoltenVK.dylib").path),
           fm.fileExists(atPath: clonedWineRoot.appendingPathComponent("lib64/libMoltenVK.dylib").path) {
            return IsolatedAccelVKRuntimeResult(
                wineRoot: clonedWineRoot.path,
                frameworksDir: clonedFWDir?.path,
                wineBinary: expectedRunner,
                cacheDir: cacheRoot.path
            )
        }

        try fm.createDirectory(at: cacheBaseDir, withIntermediateDirectories: true)
        let tmpStage = cacheBaseDir.appendingPathComponent("NVK-\(keyHash).tmp-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try fm.createDirectory(at: tmpStage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpStage) }

        func cowCopy(from src: URL, to dst: URL) throws {
            let runCP: ([String]) -> Int32 = { args in
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/bin/cp")
                p.arguments = args
                p.standardOutput = FileHandle.nullDevice
                p.standardError = FileHandle.nullDevice
                do {
                    try p.run()
                    p.waitUntilExit()
                    return p.terminationStatus
                } catch {
                    return 1
                }
            }
            var code = runCP(["-cR", src.path, dst.path])
            if code != 0 {
                try? fm.removeItem(at: dst)
                code = runCP(["-R", src.path, dst.path])
            }
            if code != 0 {
                throw NSError(domain: "VulmetNVIDIANVK", code: Int(code), userInfo: [
                    NSLocalizedDescriptionKey: "克隆隔离 NVK Wine 运行时失败 (cp exit \(code))"
                ])
            }
        }

        let stageRuntime = tmpStage.appendingPathComponent("runtime", isDirectory: true)
        try cowCopy(from: sourceCopyRoot, to: stageRuntime)
        if !cloneParentPackage, let fw = srcFWURL {
            try cowCopy(from: fw, to: tmpStage.appendingPathComponent("frameworks", isDirectory: true))
        }

        let stageWineRoot = relWineSubpath.isEmpty ? stageRuntime : stageRuntime.appendingPathComponent(relWineSubpath, isDirectory: true)
        let stageFWDir: URL?
        if let relFW = relFWSubpath {
            stageFWDir = stageRuntime.appendingPathComponent(relFW, isDirectory: true)
        } else if srcFWURL != nil {
            stageFWDir = tmpStage.appendingPathComponent("frameworks", isDirectory: true)
        } else {
            stageFWDir = nil
        }

        func purgeVulkanArtifacts(in dir: URL) {
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
            for item in items {
                let name = item.lastPathComponent
                if name.hasPrefix("libMoltenVK") || name.hasPrefix("libvulkan") || name == "apple_gptk" {
                    try? fm.removeItem(at: item)
                }
            }
        }

        let libDir = stageWineRoot.appendingPathComponent("lib", isDirectory: true)
        let lib64Dir = stageWineRoot.appendingPathComponent("lib64", isDirectory: true)
        try fm.createDirectory(at: libDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: lib64Dir, withIntermediateDirectories: true)

        purgeVulkanArtifacts(in: libDir)
        purgeVulkanArtifacts(in: lib64Dir)
        purgeVulkanArtifacts(in: libDir.appendingPathComponent("wine/x86_64-unix", isDirectory: true))
        purgeVulkanArtifacts(in: lib64Dir.appendingPathComponent("wine/x86_64-unix", isDirectory: true))

        var symlinkTargetDirs: [URL] = [libDir, lib64Dir]
        if let stageFWDir, fm.fileExists(atPath: stageFWDir.path) {
            purgeVulkanArtifacts(in: stageFWDir)
            try? fm.removeItem(at: stageFWDir.appendingPathComponent("renderer/apple_gptk", isDirectory: true))
            try? fm.removeItem(at: stageFWDir.appendingPathComponent("GStreamer.framework/Versions/1.0/lib/libMoltenVK.dylib"))
            symlinkTargetDirs.append(stageFWDir)

            let mvkCX = stageFWDir.appendingPathComponent("moltenvkcx", isDirectory: true)
            if fm.fileExists(atPath: mvkCX.path) {
                purgeVulkanArtifacts(in: mvkCX)
                symlinkTargetDirs.append(mvkCX)
            }
        }

        let symlinkNames = ["libMoltenVK.dylib", "libvulkan.1.dylib", "libvulkan.dylib"]
        for targetDir in symlinkTargetDirs {
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            for linkName in symlinkNames {
                let linkURL = targetDir.appendingPathComponent(linkName)
                try? fm.removeItem(at: linkURL)
                try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: entryLib.path)
            }
        }

        let stampData = try JSONEncoder().encode(desiredStamp)
        try stampData.write(to: tmpStage.appendingPathComponent(".vulmet-nvk-runtime.json"), options: .atomic)

        try? fm.removeItem(at: cacheRoot)
        try fm.moveItem(at: tmpStage, to: cacheRoot)

        return IsolatedAccelVKRuntimeResult(
            wineRoot: clonedWineRoot.path,
            frameworksDir: clonedFWDir?.path,
            wineBinary: expectedRunner,
            cacheDir: cacheRoot.path
        )
    }

    /// Creates a lightweight symlink shadow of `sourceFrameworksDir` excluding `libMoltenVK*`,
    /// `libvulkan*`, `moltenvkcx`, and `renderer` so `.wine` mode keeps `libfreetype`/`libgnutls`
    /// while guaranteeing `win32u.so` (`d3dkmt_init_vulkan`) never loads `MoltenVK`.
    public static func prepareMoltenVKFreeFrameworks(
        sourceFrameworksDir: String,
        cacheBaseDir: URL
    ) throws -> String {
        let fm = FileManager.default
        let srcURL = URL(fileURLWithPath: sourceFrameworksDir, isDirectory: true).standardizedFileURL
        guard fm.fileExists(atPath: srcURL.path) else {
            return sourceFrameworksDir
        }
        let keyHash = SHA256.hash(data: Data("\(srcURL.path)|nomvk-v1".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let destDir = cacheBaseDir.appendingPathComponent("WineNoMVK-\(keyHash)", isDirectory: true)
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let entries = try fm.contentsOfDirectory(at: srcURL, includingPropertiesForKeys: nil, options: [])
        var desiredNames = Set<String>()
        for entry in entries {
            let name = entry.lastPathComponent
            if name.hasPrefix("libMoltenVK")
                || name.hasPrefix("libvulkan")
                || name.lowercased() == "moltenvkcx"
                || name.lowercased() == "renderer" {
                continue
            }
            desiredNames.insert(name)
            let linkURL = destDir.appendingPathComponent(name)
            if let existing = try? fm.destinationOfSymbolicLink(atPath: linkURL.path),
               existing == entry.path {
                continue
            }
            try? fm.removeItem(at: linkURL)
            try fm.createSymbolicLink(atPath: linkURL.path, withDestinationPath: entry.path)
        }
        if let current = try? fm.contentsOfDirectory(at: destDir, includingPropertiesForKeys: nil, options: []) {
            for item in current where !desiredNames.contains(item.lastPathComponent) {
                try? fm.removeItem(at: item)
            }
        }
        return destDir.path
    }
}
