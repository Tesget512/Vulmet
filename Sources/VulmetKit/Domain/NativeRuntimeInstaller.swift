import Foundation

public struct NativeRuntimeArtifact: Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let architecture: String
    public let downloadURL: URL
    public let cacheFilename: String
    public let expectedSizeBytes: Int64
    public let minValidBytes: Int64
    public let silentArguments: [String]
    public let verifyRelativePaths: [String]
    public let sha256: String?
    public let isCabArchive: Bool

    public init(
        id: String,
        displayName: String,
        architecture: String,
        downloadURL: URL,
        cacheFilename: String,
        expectedSizeBytes: Int64,
        minValidBytes: Int64,
        silentArguments: [String],
        verifyRelativePaths: [String],
        sha256: String? = nil,
        isCabArchive: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.architecture = architecture
        self.downloadURL = downloadURL
        self.cacheFilename = cacheFilename
        self.expectedSizeBytes = expectedSizeBytes
        self.minValidBytes = minValidBytes
        self.silentArguments = silentArguments
        self.verifyRelativePaths = verifyRelativePaths
        self.sha256 = sha256
        self.isCabArchive = isCabArchive
    }
}

public struct SDKCabExtractMapping: Equatable, Sendable {
    public let artifactID: String
    public let memberFilename: String
    public let destinationRelativePath: String

    public init(artifactID: String, memberFilename: String, destinationRelativePath: String) {
        self.artifactID = artifactID
        self.memberFilename = memberFilename
        self.destinationRelativePath = destinationRelativePath
    }
}

public enum NativeRuntimeInstallStrategy: Equatable, Sendable {
    case exeInstaller(
        dllOverrides: [String: String],
        replaceWineBuiltinRelativePaths: [String] = []
    )
    case sdkCabExtract(
        mappings: [SDKCabExtractMapping],
        dllOverrides: [String: String]
    )
    case directXRedistExtract(
        cabPatternsX86: [String],
        cabPatternsX64: [String],
        dllPatterns: [String],
        dllOverrides: [String: String],
        registerXACT: Bool
    )
}

public struct NativeRuntimePackage: Equatable, Sendable {
    public let verb: String
    public let displayName: String
    public let preferDirectFirst: Bool
    public let acceptedExitCodes: Set<Int32>
    public let artifacts: [NativeRuntimeArtifact]
    public let strategy: NativeRuntimeInstallStrategy

    public init(
        verb: String,
        displayName: String,
        preferDirectFirst: Bool,
        acceptedExitCodes: Set<Int32>,
        artifacts: [NativeRuntimeArtifact],
        strategy: NativeRuntimeInstallStrategy = .exeInstaller(dllOverrides: [:])
    ) {
        self.verb = verb
        self.displayName = displayName
        self.preferDirectFirst = preferDirectFirst
        self.acceptedExitCodes = acceptedExitCodes
        self.artifacts = artifacts
        self.strategy = strategy
    }
}

public enum PEValidationResult: Equatable, Sendable {
    case valid(sizeBytes: Int64)
    case invalid(reason: String)

    public var isValid: Bool {
        if case .valid = self { return true }
        return false
    }
}

public struct RuntimeVerbPartition: Equatable, Sendable {
    public let native: [String]
    public let winetricks: [String]

    public init(native: [String], winetricks: [String]) {
        self.native = native
        self.winetricks = winetricks
    }
}

public struct RuntimeVerbSkip: Equatable, Sendable {
    public let verb: String
    public let reason: String
    public let supersededBy: String?

    public init(verb: String, reason: String, supersededBy: String? = nil) {
        self.verb = verb
        self.reason = reason
        self.supersededBy = supersededBy
    }
}

public struct RuntimeVerbPlan: Equatable, Sendable {
    public let selected: [String]
    public let skipped: [RuntimeVerbSkip]

    public init(selected: [String], skipped: [RuntimeVerbSkip]) {
        self.selected = selected
        self.skipped = skipped
    }
}

/// Native high-speed runtime installer definitions, cache paths, PE header validation,
/// DirectX/SDK CAB deployment specs, VC++ 2015-2022 deduplication, and `winetricks.log` bookkeeping.
public enum NativeRuntimeInstaller {
    public static let vc14LegacyAliases: Set<String> = ["vcrun2015", "vcrun2017", "vcrun2019"]
    public static let vc14CanonicalVerb = "vcrun2022"

    public static let vcRedistX64URL = URL(
        string: "https://aka.ms/vs/17/release/vc_redist.x64.exe"
    )!
    public static let vcRedistX86URL = URL(
        string: "https://aka.ms/vs/17/release/vc_redist.x86.exe"
    )!

    public static let directXJun2010RedistURL = URL(
        string: "https://download.microsoft.com/download/8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe"
    )!
    public static let directXJun2010RedistSHA256 = "053f76dcbb28802e23341b6a787e3b0791c0fa5c8d4d011b1044172dbf89c73b"

    public static let lavFiltersInstallerURL = URL(
        string: "https://github.com/Nevcairiel/LAVFilters/releases/download/0.74.1/LAVFilters-0.74.1-Installer.exe"
    )!
    public static let lavFiltersInstallerSHA256 = "181e24428eaa34d0121cd53ec829c18e52d028689e12a7326f952989daa44ddb"

    private static let sharedDirectXArtifact = NativeRuntimeArtifact(
        id: "directx-jun2010-redist",
        displayName: "directx_Jun2010_redist.exe",
        architecture: "directx9",
        downloadURL: directXJun2010RedistURL,
        cacheFilename: "directx_Jun2010_redist.exe",
        expectedSizeBytes: 100_272_000,
        minValidBytes: 50_000_000,
        silentArguments: [],
        verifyRelativePaths: [],
        sha256: directXJun2010RedistSHA256
    )

    public static let vcrun2022Package = NativeRuntimePackage(
        verb: "vcrun2022",
        displayName: "Visual C++ 2015-2022 Redistributable (x64 + x86)",
        preferDirectFirst: true,
        // 0 = success, 3010 = success (reboot required), 1638 = newer version already installed
        acceptedExitCodes: [0, 3010, 1638],
        artifacts: [
            NativeRuntimeArtifact(
                id: "vcrun2022-x64",
                displayName: "vc_redist.x64.exe",
                architecture: "x64",
                downloadURL: vcRedistX64URL,
                cacheFilename: "vc_redist.x64.exe",
                expectedSizeBytes: 25_500_000,
                minValidBytes: 5_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/system32/vcruntime140.dll",
                    "drive_c/windows/system32/msvcp140.dll",
                ]
            ),
            NativeRuntimeArtifact(
                id: "vcrun2022-x86",
                displayName: "vc_redist.x86.exe",
                architecture: "x86",
                downloadURL: vcRedistX86URL,
                cacheFilename: "vc_redist.x86.exe",
                expectedSizeBytes: 14_000_000,
                minValidBytes: 5_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/syswow64/vcruntime140.dll",
                    "drive_c/windows/syswow64/msvcp140.dll",
                ]
            ),
        ],
        strategy: .exeInstaller(
            dllOverrides: [
                "concrt140": "native,builtin",
                "msvcp140": "native,builtin",
                "msvcp140_1": "native,builtin",
                "msvcp140_2": "native,builtin",
                "msvcp140_atomic_wait": "native,builtin",
                "msvcp140_codecvt_ids": "native,builtin",
                "vcomp140": "native,builtin",
                "vcruntime140": "native,builtin",
                "vcruntime140_1": "native,builtin",
            ],
            replaceWineBuiltinRelativePaths: [
                "drive_c/windows/system32/msvcp140.dll",
                "drive_c/windows/system32/msvcp140_2.dll",
                "drive_c/windows/syswow64/msvcp140.dll",
                "drive_c/windows/syswow64/msvcp140_2.dll",
            ]
        )
    )

    public static let vcrun2013Package = NativeRuntimePackage(
        verb: "vcrun2013",
        displayName: "Visual C++ 2013 Redistributable (x64 + x86)",
        preferDirectFirst: true,
        acceptedExitCodes: [0, 3010, 1638],
        artifacts: [
            NativeRuntimeArtifact(
                id: "vcrun2013-x64",
                displayName: "vcredist_2013_x64.exe",
                architecture: "vcrun2013-x64",
                downloadURL: URL(string: "https://download.microsoft.com/download/0/5/6/056dcda9-d667-4e27-8001-8a0c6971d6b1/vcredist_x64.exe")!,
                cacheFilename: "vcredist_x64.exe",
                expectedSizeBytes: 7_200_000,
                minValidBytes: 2_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/system32/msvcp120.dll",
                    "drive_c/windows/system32/msvcr120.dll",
                ],
                sha256: "20e2645b7cd5873b1fa3462b99a665ac8d6e14aae83ded9d875fea35ffdd7d7e"
            ),
            NativeRuntimeArtifact(
                id: "vcrun2013-x86",
                displayName: "vcredist_2013_x86.exe",
                architecture: "vcrun2013-x86",
                downloadURL: URL(string: "https://download.microsoft.com/download/0/5/6/056dcda9-d667-4e27-8001-8a0c6971d6b1/vcredist_x86.exe")!,
                cacheFilename: "vcredist_x86.exe",
                expectedSizeBytes: 6_500_000,
                minValidBytes: 2_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/syswow64/msvcp120.dll",
                    "drive_c/windows/syswow64/msvcr120.dll",
                ],
                sha256: "89f4e593ea5541d1c53f983923124f9fd061a1c0c967339109e375c661573c17"
            ),
        ],
        strategy: .exeInstaller(
            dllOverrides: [
                "atl120": "native,builtin",
                "msvcp120": "native,builtin",
                "msvcr120": "native,builtin",
                "vcomp120": "native,builtin",
            ],
            replaceWineBuiltinRelativePaths: [
                "drive_c/windows/system32/msvcp120.dll",
                "drive_c/windows/system32/msvcr120.dll",
                "drive_c/windows/system32/vcomp120.dll",
                "drive_c/windows/syswow64/msvcp120.dll",
                "drive_c/windows/syswow64/msvcr120.dll",
                "drive_c/windows/syswow64/vcomp120.dll",
            ]
        )
    )

    public static let vcrun2012Package = NativeRuntimePackage(
        verb: "vcrun2012",
        displayName: "Visual C++ 2012 Redistributable (x64 + x86)",
        preferDirectFirst: true,
        acceptedExitCodes: [0, 3010, 1638],
        artifacts: [
            NativeRuntimeArtifact(
                id: "vcrun2012-x64",
                displayName: "vcredist_2012_x64.exe",
                architecture: "vcrun2012-x64",
                downloadURL: URL(string: "https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x64.exe")!,
                cacheFilename: "vcredist_x64.exe",
                expectedSizeBytes: 7_180_000,
                minValidBytes: 2_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/system32/msvcp110.dll",
                    "drive_c/windows/system32/msvcr110.dll",
                ],
                sha256: "681be3e5ba9fd3da02c09d7e565adfa078640ed66a0d58583efad2c1e3cc4064"
            ),
            NativeRuntimeArtifact(
                id: "vcrun2012-x86",
                displayName: "vcredist_2012_x86.exe",
                architecture: "vcrun2012-x86",
                downloadURL: URL(string: "https://download.microsoft.com/download/1/6/B/16B06F60-3B20-4FF2-B699-5E9B7962F9AE/VSU_4/vcredist_x86.exe")!,
                cacheFilename: "vcredist_x86.exe",
                expectedSizeBytes: 6_550_000,
                minValidBytes: 2_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/syswow64/msvcp110.dll",
                    "drive_c/windows/syswow64/msvcr110.dll",
                ],
                sha256: "b924ad8062eaf4e70437c8be50fa612162795ff0839479546ce907ffa8d6e386"
            ),
        ],
        strategy: .exeInstaller(
            dllOverrides: [
                "atl110": "native,builtin",
                "msvcp110": "native,builtin",
                "msvcr110": "native,builtin",
                "vcomp110": "native,builtin",
            ]
        )
    )

    public static let vcrun2010Package = NativeRuntimePackage(
        verb: "vcrun2010",
        displayName: "Visual C++ 2010 Redistributable (x64 + x86)",
        preferDirectFirst: true,
        acceptedExitCodes: [0, 3010, 1638],
        artifacts: [
            NativeRuntimeArtifact(
                id: "vcrun2010-x64",
                displayName: "vcredist_2010_x64.exe",
                architecture: "vcrun2010-x64",
                downloadURL: URL(string: "https://download.microsoft.com/download/A/8/0/A80747C3-41BD-45DF-B505-E9710D2744E0/vcredist_x64.exe")!,
                cacheFilename: "vcredist_x64.exe",
                expectedSizeBytes: 5_700_000,
                minValidBytes: 2_000_000,
                silentArguments: ["/q", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/system32/msvcp100.dll",
                    "drive_c/windows/system32/msvcr100.dll",
                ],
                sha256: "2fddbc3aaaab784c16bc673c3bae5f80929d5b372810dbc28649283566d33255"
            ),
            NativeRuntimeArtifact(
                id: "vcrun2010-x86",
                displayName: "vcredist_2010_x86.exe",
                architecture: "vcrun2010-x86",
                downloadURL: URL(string: "https://download.microsoft.com/download/5/B/C/5BC5DBB3-652D-4DCE-B14A-475AB85EEF6E/vcredist_x86.exe")!,
                cacheFilename: "vcredist_x86.exe",
                expectedSizeBytes: 5_000_000,
                minValidBytes: 2_000_000,
                silentArguments: ["/q", "/norestart"],
                verifyRelativePaths: [
                    "drive_c/windows/syswow64/msvcp100.dll",
                    "drive_c/windows/syswow64/msvcr100.dll",
                ],
                sha256: "31d32fa39d52cac9a765a43660431f7a127eee784b54b2f5e2af3e2b763a1af8"
            ),
        ],
        strategy: .exeInstaller(
            dllOverrides: [
                "atl100": "native,builtin",
                "msvcp100": "native,builtin",
                "msvcr100": "native,builtin",
                "vcomp100": "native,builtin",
            ]
        )
    )

    public static let vcrun2008Package = NativeRuntimePackage(
        verb: "vcrun2008",
        displayName: "Visual C++ 2008 Redistributable (x64 + x86)",
        preferDirectFirst: true,
        acceptedExitCodes: [0, 3010, 1638],
        artifacts: [
            NativeRuntimeArtifact(
                id: "vcrun2008-x64",
                displayName: "vcredist_2008_x64.exe",
                architecture: "vcrun2008-x64",
                downloadURL: URL(string: "https://download.microsoft.com/download/5/D/8/5D8C65CB-C849-4025-8E95-C3966CAFD8AE/vcredist_x64.exe")!,
                cacheFilename: "vcredist_x64.exe",
                expectedSizeBytes: 5_200_000,
                minValidBytes: 2_000_000,
                silentArguments: ["/q"],
                verifyRelativePaths: [],
                sha256: "c5e273a4a16ab4d5471e91c7477719a2f45ddadb76c7f98a38fa5074a6838654"
            ),
            NativeRuntimeArtifact(
                id: "vcrun2008-x86",
                displayName: "vcredist_2008_x86.exe",
                architecture: "vcrun2008-x86",
                downloadURL: URL(string: "https://download.microsoft.com/download/5/D/8/5D8C65CB-C849-4025-8E95-C3966CAFD8AE/vcredist_x86.exe")!,
                cacheFilename: "vcredist_x86.exe",
                expectedSizeBytes: 4_500_000,
                minValidBytes: 2_000_000,
                silentArguments: ["/q"],
                verifyRelativePaths: [],
                sha256: "8742bcbf24ef328a72d2a27b693cc7071e38d3bb4b9b44dec42aa3d2c8d61d92"
            ),
        ],
        strategy: .exeInstaller(
            dllOverrides: [
                "atl90": "native,builtin",
                "msvcm90": "native,builtin",
                "msvcp90": "native,builtin",
                "msvcr90": "native,builtin",
                "vcomp90": "native,builtin",
            ]
        )
    )

    public static let dotnetDesktop6Package = NativeRuntimePackage(
        verb: "dotnetdesktop6",
        displayName: ".NET 6 Desktop Runtime (x64 + x86)",
        preferDirectFirst: true,
        acceptedExitCodes: [0, 3010, 1638],
        artifacts: [
            NativeRuntimeArtifact(
                id: "dotnetdesktop6-x64",
                displayName: "windowsdesktop-runtime-6.0.36-win-x64.exe",
                architecture: "dotnet6-x64",
                downloadURL: URL(string: "https://download.visualstudio.microsoft.com/download/pr/f6b6c5dc-e02d-4738-9559-296e938dabcb/b66d365729359df8e8ea131197715076/windowsdesktop-runtime-6.0.36-win-x64.exe")!,
                cacheFilename: "windowsdesktop-runtime-6.0.36-win-x64.exe",
                expectedSizeBytes: 57_500_000,
                minValidBytes: 20_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: ["drive_c/Program Files/dotnet/dotnet.exe"],
                sha256: "0d20debb26fc8b2bc84f25fbd9d4596a6364af8517ebf012e8b871127b798941"
            ),
            NativeRuntimeArtifact(
                id: "dotnetdesktop6-x86",
                displayName: "windowsdesktop-runtime-6.0.36-win-x86.exe",
                architecture: "dotnet6-x86",
                downloadURL: URL(string: "https://download.visualstudio.microsoft.com/download/pr/cdc314df-4a4c-4709-868d-b974f336f77f/acd5ab7637e456c8a3aa667661324f6d/windowsdesktop-runtime-6.0.36-win-x86.exe")!,
                cacheFilename: "windowsdesktop-runtime-6.0.36-win-x86.exe",
                expectedSizeBytes: 51_500_000,
                minValidBytes: 20_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: ["drive_c/Program Files (x86)/dotnet/dotnet.exe"],
                sha256: "4e77bd970df0a06528ee88d33e4a8c9fb85beedbdd7219b017083acf0c3aa39e"
            ),
        ],
        strategy: .exeInstaller(dllOverrides: [:])
    )

    public static let dotnetDesktop8Package = NativeRuntimePackage(
        verb: "dotnetdesktop8",
        displayName: ".NET 8 Desktop Runtime (x64 + x86)",
        preferDirectFirst: true,
        acceptedExitCodes: [0, 3010, 1638],
        artifacts: [
            NativeRuntimeArtifact(
                id: "dotnetdesktop8-x64",
                displayName: "windowsdesktop-runtime-8.0.12-win-x64.exe",
                architecture: "dotnet8-x64",
                downloadURL: URL(string: "https://download.visualstudio.microsoft.com/download/pr/f1e7ffc8-c278-4339-b460-517420724524/f36bb75b2e86a52338c4d3a90f8dac9b/windowsdesktop-runtime-8.0.12-win-x64.exe")!,
                cacheFilename: "windowsdesktop-runtime-8.0.12-win-x64.exe",
                expectedSizeBytes: 58_000_000,
                minValidBytes: 20_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: ["drive_c/Program Files/dotnet/dotnet.exe"],
                sha256: "cb51b559f343cb56e23cad2e5af8c4d1701e221a0a2a4116193a2a9375568814"
            ),
            NativeRuntimeArtifact(
                id: "dotnetdesktop8-x86",
                displayName: "windowsdesktop-runtime-8.0.12-win-x86.exe",
                architecture: "dotnet8-x86",
                downloadURL: URL(string: "https://download.visualstudio.microsoft.com/download/pr/acf6e5d3-1e2f-4072-833c-fa84a10841c5/acd48342207247f404a5aaa58d1a1ea1/windowsdesktop-runtime-8.0.12-win-x86.exe")!,
                cacheFilename: "windowsdesktop-runtime-8.0.12-win-x86.exe",
                expectedSizeBytes: 52_000_000,
                minValidBytes: 20_000_000,
                silentArguments: ["/install", "/quiet", "/norestart"],
                verifyRelativePaths: ["drive_c/Program Files (x86)/dotnet/dotnet.exe"],
                sha256: "340e30c8611af3800b74f0560f0b6f3feab82ee5cfa3fc0d115b84b08bd5456d"
            ),
        ],
        strategy: .exeInstaller(dllOverrides: [:])
    )

    public static let d3dcompiler47Package = NativeRuntimePackage(
        verb: "d3dcompiler_47",
        displayName: "Direct3D Shader Compiler 47 (x64 + x86)",
        preferDirectFirst: true,
        acceptedExitCodes: [0],
        artifacts: [
            NativeRuntimeArtifact(
                id: "d3dcompiler_47-x64-cab",
                displayName: "d3dcompiler_47_x64.cab",
                architecture: "d3dcompiler_47",
                downloadURL: URL(string: "https://download.microsoft.com/download/B/0/C/B0C80BA3-8AD6-4958-810B-6882485230B5/standalonesdk/Installers/61d57a7a82309cd161a854a6f4619e52.cab")!,
                cacheFilename: "61d57a7a82309cd161a854a6f4619e52.cab",
                expectedSizeBytes: 1_776_364,
                minValidBytes: 500_000,
                silentArguments: [],
                verifyRelativePaths: ["drive_c/windows/system32/d3dcompiler_47.dll"],
                sha256: "f736e161547095bb8d98c636b85fdfeb4070fefeee3c3745db3ce88f6eb1d9de",
                isCabArchive: true
            ),
            NativeRuntimeArtifact(
                id: "d3dcompiler_47-x86-cab",
                displayName: "d3dcompiler_47_x86.cab",
                architecture: "d3dcompiler_47",
                downloadURL: URL(string: "https://download.microsoft.com/download/B/0/C/B0C80BA3-8AD6-4958-810B-6882485230B5/standalonesdk/Installers/2630bae9681db6a9f6722366f47d055c.cab")!,
                cacheFilename: "2630bae9681db6a9f6722366f47d055c.cab",
                expectedSizeBytes: 1_488_323,
                minValidBytes: 500_000,
                silentArguments: [],
                verifyRelativePaths: ["drive_c/windows/syswow64/d3dcompiler_47.dll"],
                sha256: "d0440eb81c532dc23639c0c63f2fcde9deddb23bb4cce01c19ac6b96cc3e269d",
                isCabArchive: true
            ),
        ],
        strategy: .sdkCabExtract(
            mappings: [
                SDKCabExtractMapping(
                    artifactID: "d3dcompiler_47-x64-cab",
                    memberFilename: "fil3585cb2ea5db13cc0838f8d06b5c9679",
                    destinationRelativePath: "drive_c/windows/system32/d3dcompiler_47.dll"
                ),
                SDKCabExtractMapping(
                    artifactID: "d3dcompiler_47-x86-cab",
                    memberFilename: "fila319f706acfa16d6707473ebf29bdc7f",
                    destinationRelativePath: "drive_c/windows/syswow64/d3dcompiler_47.dll"
                ),
            ],
            dllOverrides: ["d3dcompiler_47": "native"]
        )
    )

    public static let d3dcompiler43Package = NativeRuntimePackage(
        verb: "d3dcompiler_43",
        displayName: "Direct3D Shader Compiler 43 (x64 + x86)",
        preferDirectFirst: true,
        acceptedExitCodes: [0],
        artifacts: [
            NativeRuntimeArtifact(
                id: sharedDirectXArtifact.id,
                displayName: sharedDirectXArtifact.displayName,
                architecture: sharedDirectXArtifact.architecture,
                downloadURL: sharedDirectXArtifact.downloadURL,
                cacheFilename: sharedDirectXArtifact.cacheFilename,
                expectedSizeBytes: sharedDirectXArtifact.expectedSizeBytes,
                minValidBytes: sharedDirectXArtifact.minValidBytes,
                silentArguments: [],
                verifyRelativePaths: [
                    "drive_c/windows/system32/d3dcompiler_43.dll",
                    "drive_c/windows/syswow64/d3dcompiler_43.dll",
                ],
                sha256: sharedDirectXArtifact.sha256
            )
        ],
        strategy: .directXRedistExtract(
            cabPatternsX86: ["*d3dcompiler_43*x86*"],
            cabPatternsX64: ["*d3dcompiler_43*x64*"],
            dllPatterns: ["d3dcompiler_43.dll"],
            dllOverrides: ["d3dcompiler_43": "native"],
            registerXACT: false
        )
    )

    public static let d3dx1143Package = NativeRuntimePackage(
        verb: "d3dx11_43",
        displayName: "DirectX 11 Extensions (d3dx11_43)",
        preferDirectFirst: true,
        acceptedExitCodes: [0],
        artifacts: [
            NativeRuntimeArtifact(
                id: sharedDirectXArtifact.id,
                displayName: sharedDirectXArtifact.displayName,
                architecture: sharedDirectXArtifact.architecture,
                downloadURL: sharedDirectXArtifact.downloadURL,
                cacheFilename: sharedDirectXArtifact.cacheFilename,
                expectedSizeBytes: sharedDirectXArtifact.expectedSizeBytes,
                minValidBytes: sharedDirectXArtifact.minValidBytes,
                silentArguments: [],
                verifyRelativePaths: [
                    "drive_c/windows/system32/d3dx11_43.dll",
                    "drive_c/windows/syswow64/d3dx11_43.dll",
                ],
                sha256: sharedDirectXArtifact.sha256
            )
        ],
        strategy: .directXRedistExtract(
            cabPatternsX86: ["*d3dx11_43*x86*"],
            cabPatternsX64: ["*d3dx11_43*x64*"],
            dllPatterns: ["d3dx11_43.dll"],
            dllOverrides: ["d3dx11_43": "native"],
            registerXACT: false
        )
    )

    public static let d3dx9Package = NativeRuntimePackage(
        verb: "d3dx9",
        displayName: "DirectX 9 Runtime DLLs (d3dx9_24–43)",
        preferDirectFirst: true,
        acceptedExitCodes: [0],
        artifacts: [
            NativeRuntimeArtifact(
                id: sharedDirectXArtifact.id,
                displayName: sharedDirectXArtifact.displayName,
                architecture: sharedDirectXArtifact.architecture,
                downloadURL: sharedDirectXArtifact.downloadURL,
                cacheFilename: sharedDirectXArtifact.cacheFilename,
                expectedSizeBytes: sharedDirectXArtifact.expectedSizeBytes,
                minValidBytes: sharedDirectXArtifact.minValidBytes,
                silentArguments: [],
                verifyRelativePaths: [
                    "drive_c/windows/system32/d3dx9_43.dll",
                    "drive_c/windows/syswow64/d3dx9_43.dll",
                ],
                sha256: sharedDirectXArtifact.sha256
            )
        ],
        strategy: .directXRedistExtract(
            cabPatternsX86: ["*d3dx9*x86*"],
            cabPatternsX64: ["*d3dx9*x64*"],
            dllPatterns: ["d3dx9*.dll"],
            dllOverrides: Dictionary(
                uniqueKeysWithValues: (24...43).map { ("d3dx9_\($0)", "native") }
            ),
            registerXACT: false
        )
    )

    public static let xinputPackage = NativeRuntimePackage(
        verb: "xinput",
        displayName: "DirectX XInput Controller Runtime",
        preferDirectFirst: true,
        acceptedExitCodes: [0],
        artifacts: [
            NativeRuntimeArtifact(
                id: sharedDirectXArtifact.id,
                displayName: sharedDirectXArtifact.displayName,
                architecture: sharedDirectXArtifact.architecture,
                downloadURL: sharedDirectXArtifact.downloadURL,
                cacheFilename: sharedDirectXArtifact.cacheFilename,
                expectedSizeBytes: sharedDirectXArtifact.expectedSizeBytes,
                minValidBytes: sharedDirectXArtifact.minValidBytes,
                silentArguments: [],
                verifyRelativePaths: [
                    "drive_c/windows/system32/xinput1_3.dll",
                    "drive_c/windows/syswow64/xinput1_3.dll",
                ],
                sha256: sharedDirectXArtifact.sha256
            )
        ],
        strategy: .directXRedistExtract(
            cabPatternsX86: ["*_xinput_*x86*"],
            cabPatternsX64: ["*_xinput_*x64*"],
            dllPatterns: ["xinput*.dll"],
            dllOverrides: [
                "xinput1_1": "native",
                "xinput1_2": "native",
                "xinput1_3": "native",
                "xinput9_1_0": "native",
            ],
            registerXACT: false
        )
    )

    public static let xactPackage = NativeRuntimePackage(
        verb: "xact",
        displayName: "DirectX XACT / XAudio2 Legacy Audio",
        preferDirectFirst: true,
        acceptedExitCodes: [0],
        artifacts: [
            NativeRuntimeArtifact(
                id: sharedDirectXArtifact.id,
                displayName: sharedDirectXArtifact.displayName,
                architecture: sharedDirectXArtifact.architecture,
                downloadURL: sharedDirectXArtifact.downloadURL,
                cacheFilename: sharedDirectXArtifact.cacheFilename,
                expectedSizeBytes: sharedDirectXArtifact.expectedSizeBytes,
                minValidBytes: sharedDirectXArtifact.minValidBytes,
                silentArguments: [],
                verifyRelativePaths: [
                    "drive_c/windows/system32/xactengine3_7.dll",
                    "drive_c/windows/syswow64/xactengine3_7.dll",
                ],
                sha256: sharedDirectXArtifact.sha256
            )
        ],
        strategy: .directXRedistExtract(
            cabPatternsX86: ["*_xact_*x86*", "*_x3daudio_*x86*", "*_xaudio_*x86*"],
            cabPatternsX64: ["*_xact_*x64*", "*_x3daudio_*x64*", "*_xaudio_*x64*"],
            dllPatterns: ["xactengine*.dll", "xaudio*.dll", "x3daudio*.dll", "xapofx*.dll"],
            dllOverrides: {
                var map: [String: String] = [:]
                for i in 0...7 {
                    map["xaudio2_\(i)"] = "native,builtin"
                    map["x3daudio1_\(i)"] = "native,builtin"
                }
                for i in 1...5 {
                    map["xapofx1_\(i)"] = "native,builtin"
                }
                for i in 0...10 {
                    map["xactengine2_\(i)"] = "native,builtin"
                }
                for i in 0...7 {
                    map["xactengine3_\(i)"] = "native,builtin"
                }
                return map
            }(),
            registerXACT: true
        )
    )

    public static let lavFiltersPackage = NativeRuntimePackage(
        verb: "lavfilters",
        displayName: "LAV Filters 0.74.1 (DirectShow Codecs)",
        preferDirectFirst: false,
        acceptedExitCodes: [0, 3010],
        artifacts: [
            NativeRuntimeArtifact(
                id: "lavfilters-0.74.1",
                displayName: "LAVFilters-0.74.1-Installer.exe",
                architecture: "lavfilters",
                downloadURL: lavFiltersInstallerURL,
                cacheFilename: "LAVFilters-0.74.1-Installer.exe",
                expectedSizeBytes: 13_400_000,
                minValidBytes: 5_000_000,
                silentArguments: ["/VERYSILENT", "/NORESTART"],
                verifyRelativePaths: [
                    "drive_c/Program Files (x86)/LAV Filters/x86/LAVSplitter.ax",
                ],
                sha256: lavFiltersInstallerSHA256
            )
        ],
        strategy: .exeInstaller(dllOverrides: [:])
    )

    public static let supportedPackages: [String: NativeRuntimePackage] = [
        "vcrun2022": vcrun2022Package,
        "vcrun2019": vcrun2022Package,
        "vcrun2017": vcrun2022Package,
        "vcrun2015": vcrun2022Package,
        "vcrun2013": vcrun2013Package,
        "vcrun2012": vcrun2012Package,
        "vcrun2010": vcrun2010Package,
        "vcrun2008": vcrun2008Package,
        "dotnetdesktop6": dotnetDesktop6Package,
        "dotnetdesktop8": dotnetDesktop8Package,
        "d3dcompiler_47": d3dcompiler47Package,
        "d3dcompiler_43": d3dcompiler43Package,
        "d3dx11_43": d3dx1143Package,
        "d3dx9": d3dx9Package,
        "xinput": xinputPackage,
        "xact": xactPackage,
        "lavfilters": lavFiltersPackage,
    ]

    public static func canonicalVerb(for verb: String) -> String {
        let key = verb.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if vc14LegacyAliases.contains(key) {
            return vc14CanonicalVerb
        }
        return key
    }

    public static func package(for verb: String) -> NativeRuntimePackage? {
        let key = verb.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return supportedPackages[key]
    }

    public static func supportsNativeInstall(verb: String) -> Bool {
        package(for: verb) != nil
    }

    /// Returns `true` when `url` is a Wine builtin or placeholder stub DLL (marker at PE DOS stub).
    public static func isWineBuiltinDLL(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 1024)) ?? Data()
        let builtinMarker = Data("Wine builtin DLL".utf8)
        let placeholderMarker = Data("Wine placeholder DLL".utf8)
        return head.range(of: builtinMarker) != nil || head.range(of: placeholderMarker) != nil
    }

    /// Validates a genuine native Windows DLL (valid PE + minimum size + not a Wine builtin stub).
    public static func isNativeWindowsDLL(at url: URL, minBytes: Int64 = 65_536) -> Bool {
        validatePEExecutable(at: url, minBytes: minBytes).isValid && !isWineBuiltinDLL(at: url)
    }

    /// Checks whether the target Wine prefix already has valid native VC++ 2015-2022 runtime DLLs
    /// (`vcruntime140.dll` & `msvcp140.dll`) in `system32` AND (when present on WoW64 prefixes)
    /// `syswow64`, requiring all checked files to be genuine non-Wine-builtin PE DLLs.
    public static func hasValidVCRun2022(prefixPath: String) -> Bool {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let sys32 = root.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        guard hasValidVCRun2022Pair(in: sys32) else {
            return false
        }
        let syswow64 = root.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: syswow64.path, isDirectory: &isDir), isDir.boolValue {
            guard hasValidVCRun2022Pair(in: syswow64) else {
                return false
            }
        }
        return true
    }

    private static func hasValidVCRun2022Pair(in directory: URL) -> Bool {
        let vcruntime = directory.appendingPathComponent("vcruntime140.dll")
        let msvcp = directory.appendingPathComponent("msvcp140.dll")
        return isNativeWindowsDLL(at: vcruntime, minBytes: 65_536)
            && isNativeWindowsDLL(at: msvcp, minBytes: 65_536)
    }

    /// Represents a single architecture-matched `regsvr32 /s` registration command for XACT / XAudio2.
    public struct XACTRegistrationCommand: Equatable, Sendable {
        public let architecture: String
        public let regsvr32Path: String
        public let dllWindowsPath: String

        public init(architecture: String, regsvr32Path: String, dllWindowsPath: String) {
            self.architecture = architecture
            self.regsvr32Path = regsvr32Path
            self.dllWindowsPath = dllWindowsPath
        }

        public var wineArguments: [String] {
            [regsvr32Path, "/s", dllWindowsPath]
        }
    }

    /// Builds architecture-matched `regsvr32 /s` commands for deployed XACT (`xactengine*.dll`)
    /// and XAudio2 (`xaudio2_0.dll`..`xaudio2_7.dll`, excluding unsupported `xaudio2_8+`) COM DLLs:
    /// 64-bit DLLs in `system32` are registered with `C:\windows\system32\regsvr32.exe` and
    /// 32-bit DLLs in `syswow64` are registered with `C:\windows\syswow64\regsvr32.exe`.
    public static func xactRegistrationCommands(prefixPath: String) -> [XACTRegistrationCommand] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        let allowedXAudioNames = Set((0...7).map { "xaudio2_\($0).dll" })

        func commandsForDirectory(_ dir: URL, arch: String, winDir: String, regsvr32: String) -> [XACTRegistrationCommand] {
            guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else {
                return []
            }
            let dlls = entries
                .map(\.lastPathComponent)
                .filter { name in
                    let low = name.lowercased()
                    return (low.hasPrefix("xactengine") && low.hasSuffix(".dll"))
                        || allowedXAudioNames.contains(low)
                }
                .sorted { $0.lowercased() < $1.lowercased() }
            return dlls.map { dll in
                XACTRegistrationCommand(architecture: arch, regsvr32Path: regsvr32, dllWindowsPath: "\(winDir)\\\(dll)")
            }
        }

        let sys32 = root.appendingPathComponent("drive_c/windows/system32", isDirectory: true)
        let syswow64 = root.appendingPathComponent("drive_c/windows/syswow64", isDirectory: true)
        var commands: [XACTRegistrationCommand] = []
        commands.append(contentsOf: commandsForDirectory(
            sys32,
            arch: "x64",
            winDir: #"C:\windows\system32"#,
            regsvr32: #"C:\windows\system32\regsvr32.exe"#
        ))
        commands.append(contentsOf: commandsForDirectory(
            syswow64,
            arch: "x86",
            winDir: #"C:\windows\syswow64"#,
            regsvr32: #"C:\windows\syswow64\regsvr32.exe"#
        ))
        return commands
    }

    /// Deduplicates a runtime verb queue, collapsing `vcrun2015`/`vcrun2017`/`vcrun2019` into
    /// `vcrun2022` and skipping legacy VC14 verbs when `vcrun2022` is queued or already installed
    /// in `prefixPath` — eliminating `conflicts with vcrun2022` errors.
    public static func planVerbs(
        _ verbs: [String],
        prefixPath: String? = nil,
        alreadyApplied: [String] = [],
        force: Bool = false
    ) -> RuntimeVerbPlan {
        let appliedSet = Set(
            alreadyApplied
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let prefixHasValidVC14 = prefixPath.map { hasValidVCRun2022(prefixPath: $0) } ?? false
        let alreadyHasVC2022 = appliedSet.contains(vc14CanonicalVerb) || prefixHasValidVC14

        let normalizedQueue = verbs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let queueExplicitlyHasVC2022 = normalizedQueue.contains { $0.lowercased() == vc14CanonicalVerb }

        var selected: [String] = []
        var skipped: [RuntimeVerbSkip] = []
        var seenCanonical = Set<String>()

        for clean in normalizedQueue {
            let lower = clean.lowercased()
            if vc14LegacyAliases.contains(lower) {
                if queueExplicitlyHasVC2022 {
                    skipped.append(RuntimeVerbSkip(
                        verb: lower,
                        reason: "队列已包含 vcrun2022（向下兼容 VC++ 2015–2022），自动跳过 \(lower) 以避免 conflicts with vcrun2022",
                        supersededBy: vc14CanonicalVerb
                    ))
                    continue
                }
                if !force && alreadyHasVC2022 {
                    let why = prefixHasValidVC14
                        ? "容器已存在有效的 vcruntime140.dll / msvcp140.dll（VC++ 2015–2022），自动跳过 \(lower) 以避免冲突"
                        : "容器已安装 vcrun2022（兼容 VC++ 2015–2022），自动跳过 \(lower) 以避免冲突"
                    skipped.append(RuntimeVerbSkip(
                        verb: lower,
                        reason: why,
                        supersededBy: vc14CanonicalVerb
                    ))
                    continue
                }
                if seenCanonical.insert(vc14CanonicalVerb).inserted {
                    selected.append(vc14CanonicalVerb)
                    skipped.append(RuntimeVerbSkip(
                        verb: lower,
                        reason: "\(lower) 已自动合并路由至原生 vcrun2022（微软官方 VC++ 2015–2022 Redistributable）",
                        supersededBy: vc14CanonicalVerb
                    ))
                } else {
                    skipped.append(RuntimeVerbSkip(
                        verb: lower,
                        reason: "重复的 VC++ 2015–2022 系列组件，已由 vcrun2022 统一安装",
                        supersededBy: vc14CanonicalVerb
                    ))
                }
                continue
            }

            if lower == vc14CanonicalVerb {
                if !force && alreadyHasVC2022 {
                    skipped.append(RuntimeVerbSkip(
                        verb: lower,
                        reason: prefixHasValidVC14
                            ? "容器已存在有效的 vcruntime140.dll / msvcp140.dll，跳过重复安装 vcrun2022"
                            : "容器已安装 vcrun2022",
                        supersededBy: nil
                    ))
                    continue
                }
                if seenCanonical.insert(vc14CanonicalVerb).inserted {
                    selected.append(vc14CanonicalVerb)
                }
                continue
            }

            if !force && appliedSet.contains(lower) {
                skipped.append(RuntimeVerbSkip(
                    verb: clean,
                    reason: "容器已安装 \(clean)",
                    supersededBy: nil
                ))
                continue
            }
            if seenCanonical.insert(lower).inserted {
                selected.append(supportsNativeInstall(verb: lower) ? lower : clean)
            }
        }

        return RuntimeVerbPlan(selected: selected, skipped: skipped)
    }

    /// Partitions requested verbs into native high-speed installers first,
    /// automatically merging `vcrun2015`/`vcrun2017`/`vcrun2019` into `vcrun2022`
    /// and leaving only long-tail verbs for managed Winetricks execution.
    public static func partitionVerbs(_ verbs: [String]) -> RuntimeVerbPartition {
        var native: [String] = []
        var winetricks: [String] = []
        var seen = Set<String>()
        for raw in verbs {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = clean.lowercased()
            guard !key.isEmpty else { continue }
            let canonical = canonicalVerb(for: key)
            guard seen.insert(canonical).inserted else { continue }
            if supportsNativeInstall(verb: canonical) {
                native.append(canonical)
            } else {
                winetricks.append(clean)
            }
        }
        return RuntimeVerbPartition(native: native, winetricks: winetricks)
    }

    /// Validates a Microsoft Cabinet (`.cab`) archive by checking minimum size and `MSCF` magic bytes.
    public static func validateCabArchive(
        at url: URL,
        minBytes: Int64 = 16_384
    ) -> PEValidationResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return .invalid(reason: "文件不存在：\(url.lastPathComponent)")
        }
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let sizeNum = attrs[.size] as? NSNumber else {
            return .invalid(reason: "无法读取文件大小：\(url.lastPathComponent)")
        }
        let fileSize = sizeNum.int64Value
        guard fileSize >= minBytes else {
            return .invalid(reason: "CAB 归档体积异常（\(fileSize) 字节，低于最小要求 \(minBytes) 字节）")
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .invalid(reason: "无法打开 CAB 文件：\(url.lastPathComponent)")
        }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 4)) ?? Data()
        guard header.count == 4,
              header[0] == 0x4D, header[1] == 0x53, header[2] == 0x43, header[3] == 0x46 else {
            return .invalid(reason: "文件缺少有效的 MSCF Cabinet 文件头")
        }
        return .valid(sizeBytes: fileSize)
    }

    public static func cacheDirectoryURL(supportDir: URL) -> URL {
        supportDir.appendingPathComponent("Cache/Runtimes", isDirectory: true)
    }

    public static func cachedArtifactURL(
        for artifact: NativeRuntimeArtifact,
        supportDir: URL
    ) -> URL {
        cacheDirectoryURL(supportDir: supportDir)
            .appendingPathComponent(artifact.architecture, isDirectory: true)
            .appendingPathComponent(artifact.cacheFilename)
    }

    /// Validates a downloaded Windows PE executable (`.exe` / `.dll`) by checking
    /// minimum byte size and DOS `MZ` header (plus optional `PE\0\0` signature when `e_lfanew` is present).
    public static func validatePEExecutable(
        at url: URL,
        minBytes: Int64 = 65_536
    ) -> PEValidationResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return .invalid(reason: "文件不存在：\(url.lastPathComponent)")
        }
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let sizeNum = attrs[.size] as? NSNumber else {
            return .invalid(reason: "无法读取文件大小：\(url.lastPathComponent)")
        }
        let fileSize = sizeNum.int64Value
        guard fileSize >= minBytes else {
            return .invalid(
                reason: "安装包体积异常（\(fileSize) 字节，低于最小要求 \(minBytes) 字节），可能被网络重定向或下载中断"
            )
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .invalid(reason: "无法打开安装包文件：\(url.lastPathComponent)")
        }
        defer { try? handle.close() }

        let header = (try? handle.read(upToCount: 64)) ?? Data()
        guard header.count >= 2, header[0] == 0x4D, header[1] == 0x5A else {
            return .invalid(
                reason: "安装包缺少有效的 Windows PE (MZ) 文件头，可能下载到了错误页面或 HTML 重定向"
            )
        }
        if header.count >= 64 {
            let peOffset = UInt32(header[60])
                | (UInt32(header[61]) << 8)
                | (UInt32(header[62]) << 16)
                | (UInt32(header[63]) << 24)
            if peOffset >= 64, Int64(peOffset) + 4 <= fileSize {
                try? handle.seek(toOffset: UInt64(peOffset))
                let sig = (try? handle.read(upToCount: 4)) ?? Data()
                if sig.count == 4,
                   !(sig[0] == 0x50 && sig[1] == 0x45 && sig[2] == 0x00 && sig[3] == 0x00) {
                    return .invalid(
                        reason: "安装包 PE 签名校验失败（偏移 0x\(String(peOffset, radix: 16)) 处非 PE\\0\\0）"
                    )
                }
            }
        }
        return .valid(sizeBytes: fileSize)
    }

    /// Verifies that all expected DLLs for the package exist inside the target Wine prefix.
    public static func missingVerificationFiles(
        for package: NativeRuntimePackage,
        prefixPath: String
    ) -> [String] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        var missing: [String] = []
        for artifact in package.artifacts {
            for rel in artifact.verifyRelativePaths {
                let full = root.appendingPathComponent(rel).path
                if !fm.fileExists(atPath: full) {
                    missing.append(rel)
                }
            }
        }
        return missing
    }

    /// Idempotently appends an installed verb to `<prefix>/winetricks.log` so both
    /// Vulmet and Winetricks recognize the runtime as installed.
    public static func recordInstalledVerb(
        _ verb: String,
        prefixPath: String
    ) throws {
        let clean = verb.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let root = URL(fileURLWithPath: prefixPath, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let logURL = root.appendingPathComponent("winetricks.log")
        var lines: [String] = []
        if let existing = try? String(contentsOf: logURL, encoding: .utf8) {
            lines = existing
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if !lines.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
            lines.append(clean)
            let output = lines.joined(separator: "\n") + "\n"
            try output.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }

    /// Formats human-readable download progress including MB/MB and speed.
    public static func formatDownloadProgress(
        label: String,
        writtenBytes: Int64,
        totalBytes: Int64,
        bytesPerSecond: Double?
    ) -> String {
        let writtenMB = Double(max(0, writtenBytes)) / 1_048_576.0
        let totalStr: String
        if totalBytes > 0 {
            let totalMB = Double(totalBytes) / 1_048_576.0
            totalStr = String(format: "%.1f MB", totalMB)
        } else {
            totalStr = "?"
        }
        let sizePart = String(format: "%.1f MB / %@", writtenMB, totalStr)
        if let bps = bytesPerSecond, bps > 1_024 {
            let speedStr: String
            if bps >= 1_048_576 {
                speedStr = String(format: "%.1f MB/s", bps / 1_048_576.0)
            } else {
                speedStr = String(format: "%.0f KB/s", bps / 1_024.0)
            }
            return "正在下载 \(label) — \(sizePart) (\(speedStr))"
        }
        return "正在下载 \(label) — \(sizePart)"
    }

    /// Formats `MM:SS` elapsed duration for long-running task subtitles.
    public static func formatElapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
