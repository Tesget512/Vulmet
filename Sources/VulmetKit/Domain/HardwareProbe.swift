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

        return NativeHardwareReport(host: host, gpus: gpus, rdna: rdna)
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
