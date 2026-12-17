import Darwin
import Foundation
import IOKit
import Metal

public struct AMDRDNADetection: Equatable, Sendable {
    public let isAMDRDNA: Bool
    public let acceleratorClass: String?
    public let metalPluginName: String?

    public init(isAMDRDNA: Bool, acceleratorClass: String? = nil, metalPluginName: String? = nil) {
        self.isAMDRDNA = isAMDRDNA
        self.acceleratorClass = acceleratorClass
        self.metalPluginName = metalPluginName
    }
}

/// Runtime detection of NVIDIA GPUs (`0x10de`) and loaded macOS NVK/NullMoth kernel drivers
/// (`NVAccel` / `NVRM` in IORegistry).
public struct NVIDIADriverDetection: Equatable, Sendable {
    public let hasNVIDIAGPU: Bool
    public let nvAccelLoaded: Bool
    public let nvrmLoaded: Bool
    public let acceleratorClass: String?
    public let metalPluginName: String?
    public let gpuName: String?

    public var driverLoaded: Bool {
        nvAccelLoaded || nvrmLoaded
    }

    public init(
        hasNVIDIAGPU: Bool = false,
        nvAccelLoaded: Bool = false,
        nvrmLoaded: Bool = false,
        acceleratorClass: String? = nil,
        metalPluginName: String? = nil,
        gpuName: String? = nil
    ) {
        self.hasNVIDIAGPU = hasNVIDIAGPU
        self.nvAccelLoaded = nvAccelLoaded
        self.nvrmLoaded = nvrmLoaded
        self.acceleratorClass = acceleratorClass
        self.metalPluginName = metalPluginName
        self.gpuName = gpuName
    }
}

public struct NativeGPUProbeInfo: Equatable, Sendable {
    public let name: String
    public let vendorIDHex: String
    public let deviceIDHex: String
    public let registryID: UInt64
    public let isDefault: Bool
    public let hasUnifiedMemory: Bool
    public let recommendedMaxWorkingSetSize: UInt64
    public let currentAllocatedSize: UInt64
    public let maxBufferLength: UInt64
    public let apple7: Bool
    public let apple8: Bool
    public let apple9: Bool
    public let common3: Bool
    public let mac2: Bool
    public let metal3: Bool
    public let metal4: Bool
    public let argumentBuffersTier: Int
    public let readWriteTextureTier: Int
    public let supportsResidencySet: Bool
    public let supportsPlacementSparse: Bool
    public let supportsRaytracing: Bool
    public let supportsRaytracingFromRender: Bool
    public let supportsDynamicLibraries: Bool
    public let supportsFunctionPointers: Bool
    public let supportsBarycentricCoordinates: Bool
    public let atDrawBoundary: Bool
    public let atDispatchBoundary: Bool
    public let atBlitBoundary: Bool
    public let atStageBoundary: Bool
    public let spatialScaler: Bool
    public let temporalScaler: Bool
    public let binaryArchiveSupported: Bool
    public let binaryArchiveError: String
    public let isAMDRDNA: Bool
}

public struct NativeHostProbeInfo: Equatable, Sendable {
    public let arch: String
    public let cpuBrand: String
    public let osVersion: String
    public let osVersionString: String
    public let procTranslated: Int
}

public struct NativeHardwareReport: Equatable, Sendable {
    public let host: NativeHostProbeInfo
    public let gpus: [NativeGPUProbeInfo]
    public let rdna: AMDRDNADetection
    public let nvidia: NVIDIADriverDetection

    public init(
        host: NativeHostProbeInfo,
        gpus: [NativeGPUProbeInfo],
        rdna: AMDRDNADetection,
        nvidia: NVIDIADriverDetection = NVIDIADriverDetection()
    ) {
        self.host = host
        self.gpus = gpus
        self.rdna = rdna
        self.nvidia = nvidia
    }

    public var d3d12Ready: Bool {
        gpus.contains(where: { $0.metal3 || $0.mac2 || $0.apple7 })
    }
}

public enum HardwareProbe {
    /// Cached once for the lifetime of the process so polling never calls `MTLCopyAllDevices()` repeatedly.
    public static let cachedMetalDevices: [MTLDevice] = MTLCopyAllDevices()

    public static func detectAMDRDNA(
        classNames: [String],
        pluginNames: [String]
    ) -> AMDRDNADetection {
        for cls in classNames {
            if cls.localizedCaseInsensitiveContains("AMDRadeonX6000") {
                let plugin = pluginNames.first(where: { $0.localizedCaseInsensitiveContains("AMDRadeonX6000") })
                return AMDRDNADetection(
                    isAMDRDNA: true,
                    acceleratorClass: cls,
                    metalPluginName: plugin
                )
            }
        }
        for plugin in pluginNames {
            if plugin.localizedCaseInsensitiveContains("AMDRadeonX6000") {
                return AMDRDNADetection(
                    isAMDRDNA: true,
                    acceleratorClass: classNames.first,
                    metalPluginName: plugin
                )
            }
        }
        return AMDRDNADetection(
            isAMDRDNA: false,
            acceleratorClass: classNames.first,
            metalPluginName: pluginNames.first
        )
    }

    /// Pure, testable NVIDIA GPU & kernel driver classifier.
    /// Mirrors upstream `nvidia-macos-driver-nvk/nvk/native-macos/bridge.mm` (`IOServiceMatching("NVAccel")`)
    /// and `kexts/NVRM` (`NVRM` / `NVMTLDriver` / PCI vendor `0x10de`).
    public static func detectNVIDIADriver(
        classNames: [String],
        pluginNames: [String],
        serviceNames: [String] = [],
        gpus: [NativeGPUProbeInfo] = []
    ) -> NVIDIADriverDetection {
        let nvidiaGPU = gpus.first(where: { isNVIDIAGPU($0) })
        let accelClass = classNames.first(where: {
            $0.localizedCaseInsensitiveContains("NVAccel")
                || $0.localizedCaseInsensitiveContains("NVDA")
        })
        let nvmtlPlugin = pluginNames.first(where: {
            $0.localizedCaseInsensitiveContains("NVMTL")
                || $0.localizedCaseInsensitiveContains("NVDA")
        })
        let hasNVAccelService = serviceNames.contains(where: {
            $0.caseInsensitiveCompare("NVAccel") == .orderedSame
                || $0.localizedCaseInsensitiveContains("NVAccel")
        }) || (accelClass?.localizedCaseInsensitiveContains("NVAccel") == true)
        let hasNVRMService = serviceNames.contains(where: {
            $0.caseInsensitiveCompare("NVRM") == .orderedSame
        })
        let hasGPU = nvidiaGPU != nil || hasNVAccelService || hasNVRMService || nvmtlPlugin != nil
        return NVIDIADriverDetection(
            hasNVIDIAGPU: hasGPU,
            nvAccelLoaded: hasNVAccelService,
            nvrmLoaded: hasNVRMService,
            acceleratorClass: accelClass,
            metalPluginName: nvmtlPlugin,
            gpuName: nvidiaGPU?.name
        )
    }

    public static func isNVIDIAGPU(_ gpu: NativeGPUProbeInfo) -> Bool {
        let vid = gpu.vendorIDHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if vid == "0x10de" || vid == "10de" {
            return true
        }
        let low = gpu.name.lowercased()
        return low.contains("nvidia") || low.contains("geforce") || low.contains("quadro") || low.contains("rtx ") || low.contains("gtx ")
    }

    public static func isAMDGPU(_ gpu: NativeGPUProbeInfo) -> Bool {
        let vid = gpu.vendorIDHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if vid == "0x1002" || vid == "1002" {
            return true
        }
        let low = gpu.name.lowercased()
        return gpu.isAMDRDNA || low.contains("amd") || low.contains("radeon")
    }

    /// Resolves the primary active discrete GPU vendor (`"0x1002"` AMD or `"0x10de"` NVIDIA)
    /// on multi-GPU hosts by checking `isDefault` first, then discrete GPU entries.
    public static func preferredDiscreteGPUVendor(
        gpus: [NativeGPUProbeInfo],
        rdna: AMDRDNADetection,
        nvidia: NVIDIADriverDetection
    ) -> String? {
        if let defaultGPU = gpus.first(where: { $0.isDefault }) {
            if isNVIDIAGPU(defaultGPU) { return "0x10de" }
            if isAMDGPU(defaultGPU) { return "0x1002" }
        }
        let hasAMD = gpus.contains(where: { isAMDGPU($0) }) || rdna.isAMDRDNA
        let hasNV = gpus.contains(where: { isNVIDIAGPU($0) }) || nvidia.hasNVIDIAGPU
        if hasNV && !hasAMD { return "0x10de" }
        if hasAMD && !hasNV { return "0x1002" }
        if rdna.isAMDRDNA && !nvidia.driverLoaded { return "0x1002" }
        if nvidia.driverLoaded && !rdna.isAMDRDNA { return "0x10de" }
        return nil
    }

    private static func hasIOKitService(named name: String) -> Bool {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching(name) else { return false }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return false
        }
        defer { IOObjectRelease(iterator) }
        let first = IOIteratorNext(iterator)
        if first != 0 {
            IOObjectRelease(first)
            return true
        }
        return false
    }

    public static func detectNVIDIADriverViaIOKit(gpus: [NativeGPUProbeInfo] = []) -> NVIDIADriverDetection {
        var classNames: [String] = []
        var pluginNames: [String] = []
        var serviceNames: [String] = []

        if hasIOKitService(named: "NVAccel") {
            serviceNames.append("NVAccel")
        }
        if hasIOKitService(named: "NVRM") {
            serviceNames.append("NVRM")
        }

        var iterator: io_iterator_t = 0
        if let matching = IOServiceMatching("IOAccelerator"),
           IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS {
            defer { IOObjectRelease(iterator) }
            var service = IOIteratorNext(iterator)
            while service != 0 {
                defer {
                    IOObjectRelease(service)
                    service = IOIteratorNext(iterator)
                }
                var nameBuf = [CChar](repeating: 0, count: 256)
                if IOObjectGetClass(service, &nameBuf) == KERN_SUCCESS {
                    let cls = String(cString: nameBuf)
                    if !cls.isEmpty { classNames.append(cls) }
                }
                if let propsRef = IORegistryEntryCreateCFProperty(
                    service,
                    "MetalPluginName" as CFString,
                    kCFAllocatorDefault,
                    0
                )?.takeRetainedValue() as? String, !propsRef.isEmpty {
                    pluginNames.append(propsRef)
                }
            }
        }
        return detectNVIDIADriver(
            classNames: classNames,
            pluginNames: pluginNames,
            serviceNames: serviceNames,
            gpus: gpus
        )
    }

    public static func detectAMDRDNAViaIOKit() -> AMDRDNADetection {
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator") else {
            return AMDRDNADetection(isAMDRDNA: false)
        }
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else {
            return AMDRDNADetection(isAMDRDNA: false)
        }
        defer { IOObjectRelease(iterator) }

        var classNames: [String] = []
        var pluginNames: [String] = []

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            var nameBuf = [CChar](repeating: 0, count: 256)
            if IOObjectGetClass(service, &nameBuf) == KERN_SUCCESS {
                let cls = String(cString: nameBuf)
                if !cls.isEmpty { classNames.append(cls) }
            }
            if let propsRef = IORegistryEntryCreateCFProperty(
                service,
                "MetalPluginName" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String, !propsRef.isEmpty {
                pluginNames.append(propsRef)
            }
        }
        return detectAMDRDNA(classNames: classNames, pluginNames: pluginNames)
    }

    public static func probeSystem() -> NativeHardwareReport {
        let rdna = detectAMDRDNAViaIOKit()
        let host = probeHost()
        let pciByRegistry = probeIOKitPCIDevices()
        let defaultID = MTLCreateSystemDefaultDevice()?.registryID

        let gpus: [NativeGPUProbeInfo] = cachedMetalDevices.enumerated().map { idx, dev in
            let apple7 = dev.supportsFamily(.apple7)
            let apple8 = dev.supportsFamily(.apple8)
            let apple9 = dev.supportsFamily(.apple9)
            let common3 = dev.supportsFamily(.common3)
            let mac2 = dev.supportsFamily(.mac2)
            let metal3 = dev.supportsFamily(.metal3)
            // Metal 4 family enum value (5002) is only available on Apple silicon + newer SDKs;
            // on x86_64 AMD/Intel GPUs Metal 4 is never supported.
            let metal4 = false

            // Hardware constraint: clamp signed underflow of currentAllocatedSize on AMD RX 6000 macOS 26.
            let rawAlloc = Int64(bitPattern: UInt64(dev.currentAllocatedSize))
            let safeAlloc: UInt64 = rawAlloc < 0 ? 0 : UInt64(rawAlloc)

            // Hardware constraint: never invoke newResidencySetWithDescriptor on non-Apple GPUs.
            let supportsResidency = apple7
            // Hardware constraint: never invoke supportsPlacementSparse unless Apple9.
            let supportsPlacementSparse = apple9

            let atDraw = dev.supportsCounterSampling(.atDrawBoundary)
            let atDispatch = dev.supportsCounterSampling(.atDispatchBoundary)
            let atBlit = dev.supportsCounterSampling(.atBlitBoundary)
            let atStage = dev.supportsCounterSampling(.atStageBoundary)

            // Check MetalFX dynamically without requiring MetalFX compile-time link.
            let hasSpatial = NSClassFromString("MTLFXSpatialScalerDescriptor") != nil && (apple7 || mac2)
            let hasTemporal = NSClassFromString("MTLFXTemporalScalerDescriptor") != nil && (apple7 || mac2)

            var archiveOK = false
            var archiveErr = ""
            let archDesc = MTLBinaryArchiveDescriptor()
            do {
                _ = try dev.makeBinaryArchive(descriptor: archDesc)
                archiveOK = true
            } catch {
                archiveOK = false
                archiveErr = error.localizedDescription
            }

            let pci = pciByRegistry[dev.registryID]
            let vendorHex = pci?.vendor ?? (dev.name.localizedCaseInsensitiveContains("AMD") ? "0x1002" : (dev.name.localizedCaseInsensitiveContains("Intel") ? "0x8086" : "0x0000"))
            let deviceHex = pci?.device ?? "0x0000"
            let isGPUAMDRDNA = rdna.isAMDRDNA && (vendorHex == "0x1002" || dev.name.localizedCaseInsensitiveContains("AMD") || dev.name.localizedCaseInsensitiveContains("Radeon"))

            return NativeGPUProbeInfo(
                name: dev.name,
                vendorIDHex: vendorHex,
                deviceIDHex: deviceHex,
                registryID: dev.registryID,
                isDefault: defaultID != nil ? (dev.registryID == defaultID) : (idx == 0),
                hasUnifiedMemory: dev.hasUnifiedMemory,
                recommendedMaxWorkingSetSize: dev.recommendedMaxWorkingSetSize,
                currentAllocatedSize: safeAlloc,
                maxBufferLength: UInt64(dev.maxBufferLength),
                apple7: apple7,
                apple8: apple8,
                apple9: apple9,
                common3: common3,
                mac2: mac2,
                metal3: metal3,
                metal4: metal4,
                argumentBuffersTier: Int(dev.argumentBuffersSupport.rawValue) + 1,
                readWriteTextureTier: Int(dev.readWriteTextureSupport.rawValue),
                supportsResidencySet: supportsResidency,
                supportsPlacementSparse: supportsPlacementSparse,
                supportsRaytracing: dev.supportsRaytracing,
                supportsRaytracingFromRender: dev.supportsRaytracingFromRender,
                supportsDynamicLibraries: dev.supportsDynamicLibraries,
                supportsFunctionPointers: dev.supportsFunctionPointers,
                supportsBarycentricCoordinates: dev.supportsShaderBarycentricCoordinates,
                atDrawBoundary: atDraw,
                atDispatchBoundary: atDispatch,
                atBlitBoundary: atBlit,
                atStageBoundary: atStage,
                spatialScaler: hasSpatial,
                temporalScaler: hasTemporal,
                binaryArchiveSupported: archiveOK,
                binaryArchiveError: archiveErr,
                isAMDRDNA: isGPUAMDRDNA
            )
        }

        let nvidia = detectNVIDIADriverViaIOKit(gpus: gpus)
        return NativeHardwareReport(host: host, gpus: gpus, rdna: rdna, nvidia: nvidia)
    }

    private static func probeHost() -> NativeHostProbeInfo {
        let arch = sysctlString("hw.machine") ?? "x86_64"
        let brand = sysctlString("machdep.cpu.brand_string") ?? "Unknown CPU"
        let osVer = sysctlString("kern.osproductversion") ?? ProcessInfo.processInfo.operatingSystemVersionString
        let osStr = ProcessInfo.processInfo.operatingSystemVersionString
        let translated = sysctlInt("sysctl.proc_translated") ?? 0
        return NativeHostProbeInfo(
            arch: arch,
            cpuBrand: brand,
            osVersion: osVer,
            osVersionString: osStr,
            procTranslated: translated
        )
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var val: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &val, &size, nil, 0) == 0 else { return nil }
        return Int(val)
    }

    private static func probeIOKitPCIDevices() -> [UInt64: (vendor: String, device: String)] {
        var map: [UInt64: (vendor: String, device: String)] = [:]
        var iterator: io_iterator_t = 0
        guard let matching = IOServiceMatching("IOAccelerator") else { return map }
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return map
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            var regID: UInt64 = 0
            IORegistryEntryGetRegistryEntryID(service, &regID)
            var parent: io_registry_entry_t = 0
            if IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS {
                defer { IOObjectRelease(parent) }
                let vData = IORegistryEntryCreateCFProperty(parent, "vendor-id" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data
                let dData = IORegistryEntryCreateCFProperty(parent, "device-id" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Data
                if let vData, vData.count >= 2, let dData, dData.count >= 2 {
                    let vid = UInt16(vData[0]) | (UInt16(vData[1]) << 8)
                    let did = UInt16(dData[0]) | (UInt16(dData[1]) << 8)
                    map[regID] = (String(format: "0x%04x", vid), String(format: "0x%04x", did))
                }
            }
        }
        return map
    }
}
