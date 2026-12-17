import Foundation

public enum VulmetCLICommandError: LocalizedError, Equatable {
    case usage(String)
    case helpRequested

    public var errorDescription: String? {
        switch self {
        case let .usage(msg):
            return msg
        case .helpRequested:
            return VulmetCLICommand.usageText
        }
    }
}

public struct VulmetLaunchOptions: Equatable, Sendable {
    public var target: String?
    public var prefix: String?
    public var exe: String?
    public var workingDir: String?
    public var accelvkDir: String?
    public var nvkDir: String?
    public var dllOverlayDir: String?
    public var overrideArgs: String?
    public var appendArgs: String?
    public var passThroughArgs: [String]
    public var steamAppID: String?
    public var backend: String?
    public var logDir: String?
    public var telemetryCSV: String?
    public var telemetryIntervalSec: Double
    public var circuitBreaker: Bool
    public var syncGPURegistry: Bool
    public var coldWarmup: Bool
    public var ensureSteamHost: Bool
    public var detach: Bool
    public var timeoutSeconds: Double?
    public var waitSwapchainSeconds: Double?
    public var profile: AutomationProfileConfig
    public var fsr4: FSR4Config?
    public var hudBackend: HUDBackend?
    public var hudPreset: MangoHUDPreset?
    public var hudMode: HUDDisplayMode?
    public var hudCorner: HUDCorner?
    public var metalHUD: Bool?
    public var nvkNativeHUD: Bool?
    public var nvkDLSS: Bool?
    public var nvkMacDrvInputShim: Bool?
    public var virtualGamepadMode: VirtualGamepadMode?
    public var virtualGamepadStatePath: String?
    public var virtualGamepadTracePath: String?
    public var virtualGamepadDir: String?

    public init(
        target: String? = nil,
        prefix: String? = nil,
        exe: String? = nil,
        workingDir: String? = nil,
        accelvkDir: String? = nil,
        nvkDir: String? = nil,
        dllOverlayDir: String? = nil,
        overrideArgs: String? = nil,
        appendArgs: String? = nil,
        passThroughArgs: [String] = [],
        steamAppID: String? = nil,
        backend: String? = nil,
        logDir: String? = nil,
        telemetryCSV: String? = nil,
        telemetryIntervalSec: Double = 1.0,
        circuitBreaker: Bool = false,
        syncGPURegistry: Bool = true,
        coldWarmup: Bool = true,
        ensureSteamHost: Bool = false,
        detach: Bool = false,
        timeoutSeconds: Double? = nil,
        waitSwapchainSeconds: Double? = nil,
        profile: AutomationProfileConfig = AutomationProfileConfig(),
        fsr4: FSR4Config? = nil,
        hudBackend: HUDBackend? = nil,
        hudPreset: MangoHUDPreset? = nil,
        hudMode: HUDDisplayMode? = nil,
        hudCorner: HUDCorner? = nil,
        metalHUD: Bool? = nil,
        nvkNativeHUD: Bool? = nil,
        nvkDLSS: Bool? = nil,
        nvkMacDrvInputShim: Bool? = nil,
        virtualGamepadMode: VirtualGamepadMode? = nil,
        virtualGamepadStatePath: String? = nil,
        virtualGamepadTracePath: String? = nil,
        virtualGamepadDir: String? = nil
    ) {
        self.target = target
        self.prefix = prefix
        self.exe = exe
        self.workingDir = workingDir
        self.accelvkDir = accelvkDir
        self.nvkDir = nvkDir
        self.dllOverlayDir = dllOverlayDir
        self.overrideArgs = overrideArgs
        self.appendArgs = appendArgs
        self.passThroughArgs = passThroughArgs
        self.steamAppID = steamAppID
        self.backend = backend
        self.logDir = logDir
        self.telemetryCSV = telemetryCSV
        self.telemetryIntervalSec = telemetryIntervalSec
        self.circuitBreaker = circuitBreaker
        self.syncGPURegistry = syncGPURegistry
        self.coldWarmup = coldWarmup
        self.ensureSteamHost = ensureSteamHost
        self.detach = detach
        self.timeoutSeconds = timeoutSeconds
        self.waitSwapchainSeconds = waitSwapchainSeconds
        self.profile = profile
        self.fsr4 = fsr4
        self.hudBackend = hudBackend
        self.hudPreset = hudPreset
        self.hudMode = hudMode
        self.hudCorner = hudCorner
        self.metalHUD = metalHUD
        self.nvkNativeHUD = nvkNativeHUD
        self.nvkDLSS = nvkDLSS
        self.nvkMacDrvInputShim = nvkMacDrvInputShim
        self.virtualGamepadMode = virtualGamepadMode
        self.virtualGamepadStatePath = virtualGamepadStatePath
        self.virtualGamepadTracePath = virtualGamepadTracePath
        self.virtualGamepadDir = virtualGamepadDir
    }
}

public enum VulmetCLICommand: Equatable, Sendable {
    case version(json: Bool)
    case hudStatus(json: Bool)
    case status(json: Bool)
    case doctor(json: Bool)
    case libraryList(json: Bool)
    case libraryShow(query: String, json: Bool)
    case prefixList(json: Bool)
    case prefixPS(prefix: String, json: Bool)
    case prefixKill(prefix: String, force: Bool, json: Bool)
    case prefixSyncGPU(prefix: String, json: Bool)
    case runtimePrepare(accelvkDir: String?, dllOverlayDir: String?, overlayOutDir: String?, skipFSR4: Bool, proxyURL: String?, json: Bool)
    case env(options: VulmetLaunchOptions, formatJSON: Bool)
    case launch(options: VulmetLaunchOptions, json: Bool)
    case exec(options: VulmetLaunchOptions, json: Bool)
    case telemetry(intervalSec: Double, count: Int?, csvPath: String?, circuitBreaker: Bool, json: Bool)
    case capture(dumpDir: String, triggerFile: String, outputPNG: String, is10Bit: Bool, timeoutSec: Double, keepRaw: Bool, json: Bool)
    case cacheInspect(json: Bool)
    case cachePruneCorrupt(sinceEpoch: TimeInterval?, untilEpoch: TimeInterval?, dryRun: Bool, json: Bool)
    case probeFSR4(accelvkDir: String?, allowIGPU: Bool, json: Bool)
    case fsr4Status(accelvkDir: String?, json: Bool)
    case fsr4Prepare(accelvkDir: String?, proxyURL: String?, customAmdxcffxURL: String?, customAmdxcffxPath: String?, force: Bool, json: Bool)
    case fsr4ImportFFX(path: String, json: Bool)
    case fsr4Scan(targetPath: String, accelvkDir: String?, json: Bool)
    case fsr4Apply(targetPath: String, config: FSR4Config, accelvkDir: String?, json: Bool)
    case fsr4Restore(targetPath: String, json: Bool)
    case gamepadStatus(statePath: String, dllDir: String?, json: Bool)
    case gamepadReset(statePath: String, disconnected: Bool, json: Bool)
    case gamepadPress(tokens: [String], statePath: String, holdMs: Int, gapMs: Int, json: Bool)
    case gamepadHold(buttons: [String], statePath: String, lt: Double?, rt: Double?, lx: Double?, ly: Double?, rx: Double?, ry: Double?, json: Bool)
    case gamepadStick(statePath: String, lx: Double?, ly: Double?, rx: Double?, ry: Double?, lt: Double?, rt: Double?, holdMs: Int?, json: Bool)

    public static let usageText = """
    Vulmet CLI (Automation & Debugging Controller)
    Usage:
      vulmet-cli version [--json]
      vulmet-cli status [--json]
      vulmet-cli doctor [--json]
      vulmet-cli library list [--json]
      vulmet-cli library show <query> [--json]
      vulmet-cli prefix list [--json]
      vulmet-cli prefix ps <prefix> [--json]
      vulmet-cli prefix kill <prefix> [--force] [--json]
      vulmet-cli prefix sync-gpu <prefix> [--json]
      vulmet-cli runtime prepare [--accelvk-dir <dir>] [--dll-overlay-dir <dir>] [--overlay-out <dir>] [--skip-fsr4] [--proxy <url>] [--json]
      vulmet-cli probe-fsr4 [--accelvk-dir <dir>] [--allow-igpu] [--json]
      vulmet-cli fsr4 status [--accelvk-dir <dir>] [--json]
      vulmet-cli fsr4 prepare [--accelvk-dir <dir>] [--proxy <url>] [--amdxcffx-url <url>] [--amdxcffx-file <path>] [--force] [--json]
      vulmet-cli fsr4 import-ffx <path-to-amdxcffx64.dll> [--json]
      vulmet-cli fsr4 scan <game-dir-or-exe> [--accelvk-dir <dir>] [--json]
      vulmet-cli fsr4 apply <game-dir-or-exe> [--fsr4-model <auto|fp8|int8|int8_lite|int8_rdna2>] [--fsr4-watermark|--no-fsr4-watermark] [--optiscaler-input <auto|dlss|xess|fsr>] [--optiscaler-proxy <dxgi|winmm|version|dbghelp>] [--optiscaler-overlay-menu|--no-optiscaler-overlay-menu] [--optiscaler-dxgi <auto|on|off>] [--amdxcffx-file <path>] [--accelvk-dir <dir>] [--json]
      vulmet-cli fsr4 restore <game-dir-or-exe> [--json]
      vulmet-cli hud status [--json]
      vulmet-cli gamepad status [--state <path>] [--virtual-gamepad-dir <dir>] [--json]
      vulmet-cli gamepad reset [--state <path>] [--disconnected] [--json]
      vulmet-cli gamepad press <BTN|WAIT:ms...> [--state <path>] [--hold-ms <ms>] [--gap-ms <ms>] [--json]
      vulmet-cli gamepad hold [BTN...] [--state <path>] [--lt <0..1>] [--rt <0..1>] [--lx <-1..1>] [--ly <-1..1>] [--rx <-1..1>] [--ry <-1..1>] [--json]
      vulmet-cli gamepad stick [--state <path>] [--lx <-1..1>] [--ly <-1..1>] [--rx <-1..1>] [--ry <-1..1>] [--lt <0..1>] [--rt <0..1>] [--hold-ms <ms>] [--json]
      vulmet-cli env <query-or-prefix> [launch/profile options] [--format shell|json]
      vulmet-cli launch <query> [launch/profile options] [--json]
      vulmet-cli exec --prefix <name-or-path> --exe <path> [launch/profile options] [-- args...]
      vulmet-cli telemetry [--interval <sec>] [--count <n>] [--csv <path>] [--circuit-breaker] [--json]
      vulmet-cli capture --dump-dir <dir> --trigger <path> --out <png> [--10bit] [--timeout <sec>] [--keep-raw] [--json]
      vulmet-cli cache inspect [--json]
      vulmet-cli cache prune-corrupt [--since <epoch>] [--until <epoch>] [--dry-run] [--json]

    Launch & Profile Options:
      --override-exe <path>      --override-args <str>      --append-args <str>
      --steam-app-id <id>        --accelvk-dir <dir>        --dll-overlay-dir <dir>
      --virtual-gamepad <off|all|xinput13|xinput14>
      --virtual-gamepad-state <path>  --virtual-gamepad-trace <path>  --virtual-gamepad-dir <dir>
      --log-dir <dir>            --frame-prof <path>        --perf-stats
      --wsi-stats                --info-log                 --wsi-dump-dir <dir>
      --wsi-dump-trigger <path>  --wsi-dump-count <n>       --wsi-dump-stride <n>
      --radv-debug <flags>       --vkd3d-debug <level>      --winedebug <flags>
      --disable-rt               --sw-rt                    --env K=V
      --fsr4-mode <auto|native|optiscaler|off>              --fsr4-model <auto|fp8|int8|int8_lite|int8_rdna2>
      --fsr4-mlfg <auto|on|off>  --fsr4-watermark           --no-fsr4-watermark
      --optiscaler-input <auto|dlss|xess|fsr>               --optiscaler-proxy <dxgi|winmm|version|dbghelp>
      --optiscaler-overlay-menu  --no-optiscaler-overlay-menu --optiscaler-dxgi <auto|on|off>
      --amdxcffx-file <path>
      --hud-backend <off|mangohud|mesa>                     --hud-preset <minimal|horizontal|detailed|custom>
      --hud <off|compact|detailed>                          --hud-corner <top-left|top-right|bottom-right|bottom-left>
      --telemetry-csv <path>     --telemetry-interval <s>   --circuit-breaker
      --no-sync-gpu-reg          --no-cold-warmup           --ensure-steam-host
      --wait-swapchain <sec>     --timeout <sec>            --detach
    """

    public static func parse(_ args: [String]) throws -> VulmetCLICommand {
        guard !args.isEmpty else {
            throw VulmetCLICommandError.helpRequested
        }
        if args.contains("-h") || args.contains("--help") {
            throw VulmetCLICommandError.helpRequested
        }

        let cmd = args[0].lowercased()
        let rest = Array(args.dropFirst())

        switch cmd {
        case "help":
            throw VulmetCLICommandError.helpRequested
        case "version":
            return .version(json: try parseFlagOnly(rest, flag: "--json"))
        case "status":
            return .status(json: try parseFlagOnly(rest, flag: "--json"))
        case "hud":
            guard rest.first == "status" else { throw VulmetCLICommandError.usage("Expected hud status [--json]") }
            return .hudStatus(json: try parseFlagOnly(Array(rest.dropFirst()), flag: "--json"))
        case "doctor":
            return .doctor(json: try parseFlagOnly(rest, flag: "--json"))
        case "library":
            return try parseLibrary(rest)
        case "prefix":
            return try parsePrefix(rest)
        case "runtime":
            return try parseRuntime(rest)
        case "env":
            return try parseEnv(rest)
        case "launch":
            let (opts, json) = try parseLaunchOrExec(rest, isExec: false)
            return .launch(options: opts, json: json)
        case "exec":
            let (opts, json) = try parseLaunchOrExec(rest, isExec: true)
            return .exec(options: opts, json: json)
        case "telemetry":
            return try parseTelemetry(rest)
        case "capture":
            return try parseCapture(rest)
        case "cache":
            return try parseCache(rest)
        case "probe-fsr4":
            return try parseProbeFSR4(rest)
        case "fsr4":
            return try parseFSR4(rest)
        case "gamepad":
            return try parseGamepad(rest)
        default:
            throw VulmetCLICommandError.usage("Unknown subcommand: \(args[0])")
        }
    }

    private static func parseFlagOnly(_ args: [String], flag: String) throws -> Bool {
        var found = false
        for a in args {
            if a == flag {
                found = true
            } else {
                throw VulmetCLICommandError.usage("Unexpected argument: \(a)")
            }
        }
        return found
    }

    private static func parseLibrary(_ args: [String]) throws -> VulmetCLICommand {
        guard let sub = args.first else {
            throw VulmetCLICommandError.usage("Missing library subcommand (list|show)")
        }
        let rest = Array(args.dropFirst())
        switch sub.lowercased() {
        case "list":
            return .libraryList(json: try parseFlagOnly(rest, flag: "--json"))
        case "show":
            var json = false
            var query: String?
            for a in rest {
                if a == "--json" {
                    json = true
                } else if a.hasPrefix("-") {
                    throw VulmetCLICommandError.usage("Unknown option for library show: \(a)")
                } else if query == nil {
                    query = a
                } else {
                    throw VulmetCLICommandError.usage("Unexpected argument: \(a)")
                }
            }
            guard let q = query, !q.isEmpty else {
                throw VulmetCLICommandError.usage("Missing <query> for library show")
            }
            return .libraryShow(query: q, json: json)
        default:
            throw VulmetCLICommandError.usage("Unknown library subcommand: \(sub)")
        }
    }

    private static func parsePrefix(_ args: [String]) throws -> VulmetCLICommand {
        guard let sub = args.first else {
            throw VulmetCLICommandError.usage("Missing prefix subcommand (list|ps|kill|sync-gpu)")
        }
        let rest = Array(args.dropFirst())
        switch sub.lowercased() {
        case "list":
            return .prefixList(json: try parseFlagOnly(rest, flag: "--json"))
        case "ps", "sync-gpu":
            var json = false
            var prefix: String?
            for a in rest {
                if a == "--json" {
                    json = true
                } else if a.hasPrefix("-") {
                    throw VulmetCLICommandError.usage("Unknown option for prefix \(sub): \(a)")
                } else if prefix == nil {
                    prefix = a
                } else {
                    throw VulmetCLICommandError.usage("Unexpected argument: \(a)")
                }
            }
            guard let p = prefix, !p.isEmpty else {
                throw VulmetCLICommandError.usage("Missing <prefix> for prefix \(sub)")
            }
            return sub.lowercased() == "ps" ? .prefixPS(prefix: p, json: json) : .prefixSyncGPU(prefix: p, json: json)
        case "kill":
            var json = false
            var force = false
            var prefix: String?
            for a in rest {
                if a == "--json" {
                    json = true
                } else if a == "--force" {
                    force = true
                } else if a.hasPrefix("-") {
                    throw VulmetCLICommandError.usage("Unknown option for prefix kill: \(a)")
                } else if prefix == nil {
                    prefix = a
                } else {
                    throw VulmetCLICommandError.usage("Unexpected argument: \(a)")
                }
            }
            guard let p = prefix, !p.isEmpty else {
                throw VulmetCLICommandError.usage("Missing <prefix> for prefix kill")
            }
            return .prefixKill(prefix: p, force: force, json: json)
        default:
            throw VulmetCLICommandError.usage("Unknown prefix subcommand: \(sub)")
        }
    }

    private static func parseRuntime(_ args: [String]) throws -> VulmetCLICommand {
        guard let sub = args.first, sub.lowercased() == "prepare" else {
            throw VulmetCLICommandError.usage("Missing or unknown runtime subcommand (expected: prepare)")
        }
        let rest = Array(args.dropFirst())
        var accelvkDir: String?
        var dllOverlayDir: String?
        var overlayOutDir: String?
        var skipFSR4 = false
        var proxyURL: String?
        var json = false
        var i = 0
        while i < rest.count {
            let a = rest[i]
            switch a {
            case "--json":
                json = true
                i += 1
            case "--skip-fsr4":
                skipFSR4 = true
                i += 1
            case "--proxy":
                guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --proxy") }
                proxyURL = rest[i + 1]
                i += 2
            case "--accelvk-dir":
                guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --accelvk-dir") }
                accelvkDir = rest[i + 1]
                i += 2
            case "--dll-overlay-dir":
                guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --dll-overlay-dir") }
                dllOverlayDir = rest[i + 1]
                i += 2
            case "--overlay-out":
                guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --overlay-out") }
                overlayOutDir = rest[i + 1]
                i += 2
            default:
                throw VulmetCLICommandError.usage("Unknown option for runtime prepare: \(a)")
            }
        }
        return .runtimePrepare(accelvkDir: accelvkDir, dllOverlayDir: dllOverlayDir, overlayOutDir: overlayOutDir, skipFSR4: skipFSR4, proxyURL: proxyURL, json: json)
    }

    private static func parseEnv(_ args: [String]) throws -> VulmetCLICommand {
        var formatJSON = false
        var filtered: [String] = []
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--format" {
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --format") }
                let fmt = restValue(args[i + 1]).lowercased()
                if fmt == "json" {
                    formatJSON = true
                } else if fmt == "shell" {
                    formatJSON = false
                } else {
                    throw VulmetCLICommandError.usage("Unsupported --format: \(args[i + 1]) (expected shell|json)")
                }
                i += 2
            } else {
                filtered.append(a)
                i += 1
            }
        }
        let (opts, jsonFlag) = try parseLaunchOrExec(filtered, isExec: false)
        return .env(options: opts, formatJSON: formatJSON || jsonFlag)
    }

    private static func restValue(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseLaunchOrExec(_ args: [String], isExec: Bool) throws -> (VulmetLaunchOptions, Bool) {
        var opts = VulmetLaunchOptions()
        var json = false
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--" {
                opts.passThroughArgs.append(contentsOf: args.dropFirst(i + 1))
                break
            }
            switch a {
            case "--json":
                json = true
                i += 1
            case "--prefix":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --prefix") }
                opts.prefix = args[i + 1]
                i += 2
            case "--exe", "--override-exe":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for \(a)") }
                opts.exe = args[i + 1]
                i += 2
            case "--cwd":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --cwd") }
                opts.workingDir = args[i + 1]
                i += 2
            case "--accelvk-dir":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --accelvk-dir") }
                opts.accelvkDir = args[i + 1]
                i += 2
            case "--nvk-dir":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --nvk-dir") }
                opts.nvkDir = args[i + 1]
                i += 2
            case "--nvk-hud":
                opts.nvkNativeHUD = true
                i += 1
            case "--no-nvk-hud":
                opts.nvkNativeHUD = false
                i += 1
            case "--metal-hud":
                opts.metalHUD = true
                i += 1
            case "--no-metal-hud":
                opts.metalHUD = false
                i += 1
            case "--nvk-dlss":
                opts.nvkDLSS = true
                i += 1
            case "--no-nvk-dlss":
                opts.nvkDLSS = false
                i += 1
            case "--no-macdrv-input-shim":
                opts.nvkMacDrvInputShim = false
                i += 1
            case "--macdrv-input-shim":
                opts.nvkMacDrvInputShim = true
                i += 1
            case "--dll-overlay-dir":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --dll-overlay-dir") }
                opts.dllOverlayDir = args[i + 1]
                i += 2
            case "--virtual-gamepad":
                guard i + 1 < args.count, let m = VirtualGamepadMode.parse(args[i + 1]) else {
                    throw VulmetCLICommandError.usage("Invalid value for --virtual-gamepad (expected: off|all|xinput13|xinput14)")
                }
                opts.virtualGamepadMode = m
                i += 2
            case "--virtual-gamepad-state":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing path for --virtual-gamepad-state") }
                opts.virtualGamepadStatePath = args[i + 1]
                i += 2
            case "--virtual-gamepad-trace":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing path for --virtual-gamepad-trace") }
                opts.virtualGamepadTracePath = args[i + 1]
                i += 2
            case "--virtual-gamepad-dir":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing dir for --virtual-gamepad-dir") }
                opts.virtualGamepadDir = args[i + 1]
                i += 2
            case "--override-args":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --override-args") }
                opts.overrideArgs = args[i + 1]
                i += 2
            case "--append-args":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --append-args") }
                opts.appendArgs = args[i + 1]
                i += 2
            case "--steam-app-id":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --steam-app-id") }
                opts.steamAppID = args[i + 1]
                i += 2
            case "--backend":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --backend") }
                opts.backend = args[i + 1]
                i += 2
            case "--log-dir":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --log-dir") }
                opts.logDir = args[i + 1]
                i += 2
            case "--frame-prof":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --frame-prof") }
                opts.profile.frameProfPath = args[i + 1]
                i += 2
            case "--perf-stats":
                opts.profile.perfStats = true
                i += 1
            case "--wsi-stats":
                opts.profile.wsiStats = true
                i += 1
            case "--info-log":
                opts.profile.infoLog = true
                i += 1
            case "--wsi-dump-dir":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --wsi-dump-dir") }
                opts.profile.wsiDumpDir = args[i + 1]
                i += 2
            case "--wsi-dump-trigger":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --wsi-dump-trigger") }
                opts.profile.wsiDumpTrigger = args[i + 1]
                i += 2
            case "--wsi-dump-count":
                guard i + 1 < args.count, let v = Int(args[i + 1]), v > 0 else {
                    throw VulmetCLICommandError.usage("Invalid integer for --wsi-dump-count")
                }
                opts.profile.wsiDumpCount = v
                i += 2
            case "--wsi-dump-stride":
                guard i + 1 < args.count, let v = Int(args[i + 1]), v > 0 else {
                    throw VulmetCLICommandError.usage("Invalid integer for --wsi-dump-stride")
                }
                opts.profile.wsiDumpStride = v
                i += 2
            case "--radv-debug":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --radv-debug") }
                opts.profile.radvDebug = args[i + 1]
                i += 2
            case "--vkd3d-debug":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --vkd3d-debug") }
                opts.profile.vkd3dDebug = args[i + 1]
                i += 2
            case "--winedebug":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --winedebug") }
                opts.profile.wineDebug = args[i + 1]
                i += 2
            case "--disable-rt":
                opts.profile.disableRT = true
                i += 1
            case "--sw-rt":
                opts.profile.softwareRT = true
                i += 1
            case "--env":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing K=V for --env") }
                let pair = args[i + 1]
                guard let eq = pair.firstIndex(of: "=") else {
                    throw VulmetCLICommandError.usage("Invalid --env format '\(pair)' (expected KEY=VALUE)")
                }
                let k = String(pair[..<eq])
                let v = String(pair[pair.index(after: eq)...])
                guard !k.isEmpty else {
                    throw VulmetCLICommandError.usage("Empty environment key in --env")
                }
                opts.profile.extraEnv[k] = v
                i += 2
            case "--telemetry-csv":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --telemetry-csv") }
                opts.telemetryCSV = args[i + 1]
                i += 2
            case "--telemetry-interval":
                guard i + 1 < args.count, let v = Double(args[i + 1]), v > 0.05 else {
                    throw VulmetCLICommandError.usage("Invalid seconds for --telemetry-interval")
                }
                opts.telemetryIntervalSec = v
                i += 2
            case "--circuit-breaker":
                opts.circuitBreaker = true
                i += 1
            case "--no-sync-gpu-reg":
                opts.syncGPURegistry = false
                i += 1
            case "--no-cold-warmup":
                opts.coldWarmup = false
                i += 1
            case "--ensure-steam-host":
                opts.ensureSteamHost = true
                i += 1
            case "--detach":
                opts.detach = true
                i += 1
            case "--timeout":
                guard i + 1 < args.count, let v = Double(args[i + 1]), v > 0 else {
                    throw VulmetCLICommandError.usage("Invalid seconds for --timeout")
                }
                opts.timeoutSeconds = v
                i += 2
            case "--wait-swapchain":
                guard i + 1 < args.count, let v = Double(args[i + 1]), v > 0 else {
                    throw VulmetCLICommandError.usage("Invalid seconds for --wait-swapchain")
                }
                opts.waitSwapchainSeconds = v
                i += 2
            case "--fsr4-mode":
                guard i + 1 < args.count, let m = FSR4Mode(rawValue: args[i + 1].lowercased()) else {
                    throw VulmetCLICommandError.usage("Invalid value for --fsr4-mode (expected: auto|native|optiscaler|off)")
                }
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.mode = m
                opts.fsr4 = cfg
                i += 2
            case "--fsr4-model":
                guard i + 1 < args.count, let m = FSR4Model(rawValue: args[i + 1].lowercased()) else {
                    throw VulmetCLICommandError.usage("Invalid value for --fsr4-model (expected: auto|fp8|int8|int8_lite|int8_rdna2)")
                }
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.model = m
                opts.fsr4 = cfg
                i += 2
            case "--fsr4-mlfg":
                guard i + 1 < args.count, let m = FSR4MLFGMode(rawValue: args[i + 1].lowercased()) else {
                    throw VulmetCLICommandError.usage("Invalid value for --fsr4-mlfg (expected: auto|on|off)")
                }
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.mlfg = m
                opts.fsr4 = cfg
                i += 2
            case "--fsr4-watermark":
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.watermark = true
                opts.fsr4 = cfg
                i += 1
            case "--no-fsr4-watermark":
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.watermark = false
                opts.fsr4 = cfg
                i += 1
            case "--optiscaler-overlay-menu":
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.optiScalerOverlayMenu = true
                opts.fsr4 = cfg
                i += 1
            case "--no-optiscaler-overlay-menu":
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.optiScalerOverlayMenu = false
                opts.fsr4 = cfg
                i += 1
            case "--optiscaler-dxgi":
                guard i + 1 < args.count, let m = OptiScalerDxgiSpoofMode.parse(args[i + 1]) else {
                    throw VulmetCLICommandError.usage("Invalid value for --optiscaler-dxgi (expected: auto|on|off)")
                }
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.optiScalerDxgiSpoof = m
                opts.fsr4 = cfg
                i += 2
            case "--hud-backend":
                guard i + 1 < args.count, let value = HUDBackend(rawValue: args[i + 1].lowercased()) else {
                    throw VulmetCLICommandError.usage("Expected --hud-backend off|mangohud|mesa")
                }
                opts.hudBackend = value
                i += 2
            case "--hud-preset":
                guard i + 1 < args.count, let value = MangoHUDPreset(rawValue: args[i + 1].lowercased()) else {
                    throw VulmetCLICommandError.usage("Expected --hud-preset minimal|horizontal|detailed|custom")
                }
                opts.hudPreset = value
                i += 2
            case "--hud":
                guard i + 1 < args.count, let m = HUDDisplayMode.fromPersisted(args[i + 1]) else {
                    throw VulmetCLICommandError.usage("Invalid value for --hud (expected: off|compact|detailed)")
                }
                opts.hudMode = m
                i += 2
            case "--hud-corner":
                guard i + 1 < args.count, let c = HUDCorner.fromCLI(args[i + 1]) else {
                    throw VulmetCLICommandError.usage("Invalid value for --hud-corner (expected: top-left|top-right|bottom-right|bottom-left)")
                }
                opts.hudCorner = c
                i += 2
            case "--optiscaler-input":
                guard i + 1 < args.count, let m = OptiScalerInputMode(rawValue: args[i + 1].lowercased()) else {
                    throw VulmetCLICommandError.usage("Invalid value for --optiscaler-input (expected: auto|dlss|xess|fsr)")
                }
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.optiScalerInput = m
                opts.fsr4 = cfg
                i += 2
            case "--optiscaler-proxy":
                guard i + 1 < args.count, let p = OptiScalerProxyDLL.parse(args[i + 1]) else {
                    throw VulmetCLICommandError.usage("Invalid value for --optiscaler-proxy (expected: dxgi|winmm|version|dbghelp)")
                }
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.optiScalerProxy = p
                opts.fsr4 = cfg
                i += 2
            case "--amdxcffx-file":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing path for --amdxcffx-file") }
                var cfg = opts.fsr4 ?? FSR4Config()
                cfg.customAmdxcffx64Path = args[i + 1]
                opts.fsr4 = cfg
                i += 2
            default:
                if a.hasPrefix("-") {
                    throw VulmetCLICommandError.usage("Unknown option: \(a)")
                } else if !isExec && opts.target == nil {
                    opts.target = a
                    i += 1
                } else {
                    throw VulmetCLICommandError.usage("Unexpected positional argument: \(a)")
                }
            }
        }
        if isExec {
            if opts.prefix == nil || opts.exe == nil {
                throw VulmetCLICommandError.usage("exec requires --prefix <name-or-path> and --exe <path>")
            }
        } else if opts.target == nil {
            throw VulmetCLICommandError.usage("Missing <query> target")
        }
        if opts.hudPreset != nil && (opts.hudBackend ?? .mangohud) != .mangohud {
            throw VulmetCLICommandError.usage("--hud-preset requires MangoHud")
        }
        if opts.hudMode != nil && (opts.hudPreset != nil || opts.hudBackend != nil) {
            throw VulmetCLICommandError.usage("Use either legacy --hud or --hud-backend/--hud-preset")
        }
        return (opts, json)
    }

    private static func parseTelemetry(_ args: [String]) throws -> VulmetCLICommand {
        var interval = 1.0
        var count: Int? = nil
        var csvPath: String? = nil
        var circuitBreaker = false
        var json = false
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--json":
                json = true
                i += 1
            case "--circuit-breaker":
                circuitBreaker = true
                i += 1
            case "--interval":
                guard i + 1 < args.count, let v = Double(args[i + 1]), v > 0.05 else {
                    throw VulmetCLICommandError.usage("Invalid number for --interval")
                }
                interval = v
                i += 2
            case "--count":
                guard i + 1 < args.count, let v = Int(args[i + 1]), v > 0 else {
                    throw VulmetCLICommandError.usage("Invalid integer for --count")
                }
                count = v
                i += 2
            case "--csv":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing path for --csv") }
                csvPath = args[i + 1]
                i += 2
            default:
                throw VulmetCLICommandError.usage("Unknown option for telemetry: \(a)")
            }
        }
        return .telemetry(intervalSec: interval, count: count, csvPath: csvPath, circuitBreaker: circuitBreaker, json: json)
    }

    private static func parseCapture(_ args: [String]) throws -> VulmetCLICommand {
        var dumpDir: String?
        var triggerFile: String?
        var outputPNG: String?
        var is10Bit = false
        var timeoutSec = 6.0
        var keepRaw = false
        var json = false
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--json":
                json = true
                i += 1
            case "--10bit":
                is10Bit = true
                i += 1
            case "--keep-raw":
                keepRaw = true
                i += 1
            case "--dump-dir":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --dump-dir") }
                dumpDir = args[i + 1]
                i += 2
            case "--trigger":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --trigger") }
                triggerFile = args[i + 1]
                i += 2
            case "--out":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --out") }
                outputPNG = args[i + 1]
                i += 2
            case "--timeout":
                guard i + 1 < args.count, let v = Double(args[i + 1]), v > 0 else {
                    throw VulmetCLICommandError.usage("Invalid seconds for --timeout")
                }
                timeoutSec = v
                i += 2
            default:
                throw VulmetCLICommandError.usage("Unknown option for capture: \(a)")
            }
        }
        guard let d = dumpDir, let t = triggerFile, let o = outputPNG else {
            throw VulmetCLICommandError.usage("capture requires --dump-dir <dir> --trigger <path> --out <png>")
        }
        return .capture(dumpDir: d, triggerFile: t, outputPNG: o, is10Bit: is10Bit, timeoutSec: timeoutSec, keepRaw: keepRaw, json: json)
    }

    private static func parseCache(_ args: [String]) throws -> VulmetCLICommand {
        guard let sub = args.first else {
            throw VulmetCLICommandError.usage("Missing cache subcommand (inspect|prune-corrupt)")
        }
        let rest = Array(args.dropFirst())
        switch sub.lowercased() {
        case "inspect":
            return .cacheInspect(json: try parseFlagOnly(rest, flag: "--json"))
        case "prune-corrupt":
            var since: TimeInterval?
            var until: TimeInterval?
            var dryRun = false
            var json = false
            var i = 0
            while i < rest.count {
                let a = rest[i]
                switch a {
                case "--dry-run":
                    dryRun = true
                    i += 1
                case "--json":
                    json = true
                    i += 1
                case "--since":
                    guard i + 1 < rest.count, let v = TimeInterval(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid epoch seconds for --since")
                    }
                    since = v
                    i += 2
                case "--until":
                    guard i + 1 < rest.count, let v = TimeInterval(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid epoch seconds for --until")
                    }
                    until = v
                    i += 2
                default:
                    throw VulmetCLICommandError.usage("Unknown option for cache prune-corrupt: \(a)")
                }
            }
            return .cachePruneCorrupt(sinceEpoch: since, untilEpoch: until, dryRun: dryRun, json: json)
        default:
            throw VulmetCLICommandError.usage("Unknown cache subcommand: \(sub)")
        }
    }

    private static func parseProbeFSR4(_ args: [String]) throws -> VulmetCLICommand {
        var accelvkDir: String?
        var allowIGPU = false
        var json = false
        var i = 0
        while i < args.count {
            let a = args[i]
            switch a {
            case "--json": json = true; i += 1
            case "--allow-igpu": allowIGPU = true; i += 1
            case "--accelvk-dir":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --accelvk-dir") }
                accelvkDir = args[i + 1]; i += 2
            default:
                throw VulmetCLICommandError.usage("Unknown option for probe-fsr4: \(a)")
            }
        }
        return .probeFSR4(accelvkDir: accelvkDir, allowIGPU: allowIGPU, json: json)
    }

    private static func parseFSR4(_ args: [String]) throws -> VulmetCLICommand {
        guard let sub = args.first else {
            throw VulmetCLICommandError.usage("Missing fsr4 subcommand (status|prepare|import-ffx|scan|apply|restore)")
        }
        let rest = Array(args.dropFirst())
        switch sub.lowercased() {
        case "status":
            var accelvkDir: String?
            var json = false
            var i = 0
            while i < rest.count {
                switch rest[i] {
                case "--json": json = true; i += 1
                case "--accelvk-dir":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --accelvk-dir") }
                    accelvkDir = rest[i + 1]; i += 2
                default: throw VulmetCLICommandError.usage("Unknown option for fsr4 status: \(rest[i])")
                }
            }
            return .fsr4Status(accelvkDir: accelvkDir, json: json)
        case "prepare":
            var accelvkDir: String?
            var proxyURL: String?
            var customURL: String?
            var customFile: String?
            var force = false
            var json = false
            var i = 0
            while i < rest.count {
                switch rest[i] {
                case "--json": json = true; i += 1
                case "--force": force = true; i += 1
                case "--accelvk-dir":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --accelvk-dir") }
                    accelvkDir = rest[i + 1]; i += 2
                case "--proxy":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --proxy") }
                    proxyURL = rest[i + 1]; i += 2
                case "--amdxcffx-url":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --amdxcffx-url") }
                    customURL = rest[i + 1]; i += 2
                case "--amdxcffx-file":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --amdxcffx-file") }
                    customFile = rest[i + 1]; i += 2
                default: throw VulmetCLICommandError.usage("Unknown option for fsr4 prepare: \(rest[i])")
                }
            }
            return .fsr4Prepare(accelvkDir: accelvkDir, proxyURL: proxyURL, customAmdxcffxURL: customURL, customAmdxcffxPath: customFile, force: force, json: json)
        case "import-ffx":
            var path: String?
            var json = false
            for a in rest {
                if a == "--json" { json = true }
                else if a.hasPrefix("-") { throw VulmetCLICommandError.usage("Unknown option for fsr4 import-ffx: \(a)") }
                else if path == nil { path = a }
                else { throw VulmetCLICommandError.usage("Unexpected argument: \(a)") }
            }
            guard let p = path, !p.isEmpty else { throw VulmetCLICommandError.usage("Missing <path> for fsr4 import-ffx") }
            return .fsr4ImportFFX(path: p, json: json)
        case "scan":
            var target: String?
            var accelvkDir: String?
            var json = false
            var i = 0
            while i < rest.count {
                let a = rest[i]
                switch a {
                case "--json": json = true; i += 1
                case "--accelvk-dir":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --accelvk-dir") }
                    accelvkDir = rest[i + 1]; i += 2
                default:
                    if a.hasPrefix("-") { throw VulmetCLICommandError.usage("Unknown option for fsr4 scan: \(a)") }
                    else if target == nil { target = a; i += 1 }
                    else { throw VulmetCLICommandError.usage("Unexpected argument: \(a)") }
                }
            }
            guard let t = target, !t.isEmpty else { throw VulmetCLICommandError.usage("Missing <game-dir-or-exe> for fsr4 scan") }
            return .fsr4Scan(targetPath: t, accelvkDir: accelvkDir, json: json)
        case "apply":
            var target: String?
            var accelvkDir: String?
            var cfg = FSR4Config(mode: .optiscaler)
            var json = false
            var i = 0
            while i < rest.count {
                let a = rest[i]
                switch a {
                case "--json": json = true; i += 1
                case "--fsr4-watermark": cfg.watermark = true; i += 1
                case "--no-fsr4-watermark": cfg.watermark = false; i += 1
                case "--optiscaler-overlay-menu": cfg.optiScalerOverlayMenu = true; i += 1
                case "--no-optiscaler-overlay-menu": cfg.optiScalerOverlayMenu = false; i += 1
                case "--optiscaler-dxgi":
                    guard i + 1 < rest.count, let m = OptiScalerDxgiSpoofMode.parse(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid value for --optiscaler-dxgi (expected: auto|on|off)")
                    }
                    cfg.optiScalerDxgiSpoof = m; i += 2
                case "--allow-igpu": cfg.allowIGPU = true; i += 1
                case "--accelvk-dir":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing value for --accelvk-dir") }
                    accelvkDir = rest[i + 1]; i += 2
                case "--fsr4-model":
                    guard i + 1 < rest.count, let m = FSR4Model(rawValue: rest[i + 1].lowercased()) else {
                        throw VulmetCLICommandError.usage("Invalid value for --fsr4-model")
                    }
                    cfg.model = m; i += 2
                case "--optiscaler-input":
                    guard i + 1 < rest.count, let m = OptiScalerInputMode(rawValue: rest[i + 1].lowercased()) else {
                        throw VulmetCLICommandError.usage("Invalid value for --optiscaler-input")
                    }
                    cfg.optiScalerInput = m; i += 2
                case "--optiscaler-proxy":
                    guard i + 1 < rest.count, let p = OptiScalerProxyDLL.parse(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid value for --optiscaler-proxy")
                    }
                    cfg.optiScalerProxy = p; i += 2
                case "--amdxcffx-file":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing path for --amdxcffx-file") }
                    cfg.customAmdxcffx64Path = rest[i + 1]; i += 2
                default:
                    if a.hasPrefix("-") { throw VulmetCLICommandError.usage("Unknown option for fsr4 apply: \(a)") }
                    else if target == nil { target = a; i += 1 }
                    else { throw VulmetCLICommandError.usage("Unexpected argument: \(a)") }
                }
            }
            guard let t = target, !t.isEmpty else { throw VulmetCLICommandError.usage("Missing <game-dir-or-exe> for fsr4 apply") }
            return .fsr4Apply(targetPath: t, config: cfg, accelvkDir: accelvkDir, json: json)
        case "restore":
            var target: String?
            var json = false
            for a in rest {
                if a == "--json" { json = true }
                else if a.hasPrefix("-") { throw VulmetCLICommandError.usage("Unknown option for fsr4 restore: \(a)") }
                else if target == nil { target = a }
                else { throw VulmetCLICommandError.usage("Unexpected argument: \(a)") }
            }
            guard let t = target, !t.isEmpty else { throw VulmetCLICommandError.usage("Missing <game-dir-or-exe> for fsr4 restore") }
            return .fsr4Restore(targetPath: t, json: json)
        default:
            throw VulmetCLICommandError.usage("Unknown fsr4 subcommand: \(sub)")
        }
    }

    private static func parseGamepad(_ args: [String]) throws -> VulmetCLICommand {
        guard let sub = args.first else {
            throw VulmetCLICommandError.usage("Missing gamepad subcommand (status|reset|press|hold|stick)")
        }
        let rest = Array(args.dropFirst())
        var statePath = VirtualGamepadStateStore.defaultStatePath
        var json = false

        switch sub.lowercased() {
        case "status":
            var dllDir: String? = nil
            var i = 0
            while i < rest.count {
                let a = rest[i]
                switch a {
                case "--json": json = true; i += 1
                case "--state":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing path for --state") }
                    statePath = rest[i + 1]; i += 2
                case "--virtual-gamepad-dir":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing dir for --virtual-gamepad-dir") }
                    dllDir = rest[i + 1]; i += 2
                default:
                    throw VulmetCLICommandError.usage("Unknown option for gamepad status: \(a)")
                }
            }
            return .gamepadStatus(statePath: statePath, dllDir: dllDir, json: json)

        case "reset":
            var disconnected = false
            var i = 0
            while i < rest.count {
                let a = rest[i]
                switch a {
                case "--json": json = true; i += 1
                case "--disconnected": disconnected = true; i += 1
                case "--state":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing path for --state") }
                    statePath = rest[i + 1]; i += 2
                default:
                    throw VulmetCLICommandError.usage("Unknown option for gamepad reset: \(a)")
                }
            }
            return .gamepadReset(statePath: statePath, disconnected: disconnected, json: json)

        case "press":
            var holdMs = 180
            var gapMs = 450
            var tokens: [String] = []
            var i = 0
            while i < rest.count {
                let a = rest[i]
                switch a {
                case "--json": json = true; i += 1
                case "--state":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing path for --state") }
                    statePath = rest[i + 1]; i += 2
                case "--hold-ms":
                    guard i + 1 < rest.count, let v = Int(rest[i + 1]), v > 0 else {
                        throw VulmetCLICommandError.usage("Invalid integer for --hold-ms")
                    }
                    holdMs = v; i += 2
                case "--gap-ms":
                    guard i + 1 < rest.count, let v = Int(rest[i + 1]), v >= 0 else {
                        throw VulmetCLICommandError.usage("Invalid integer for --gap-ms")
                    }
                    gapMs = v; i += 2
                default:
                    if a.hasPrefix("-") {
                        throw VulmetCLICommandError.usage("Unknown option for gamepad press: \(a)")
                    }
                    tokens.append(a)
                    i += 1
                }
            }
            guard !tokens.isEmpty else {
                throw VulmetCLICommandError.usage("gamepad press requires at least one button or WAIT:<ms> token")
            }
            _ = try VirtualGamepadStep.parseSteps(tokens)
            return .gamepadPress(tokens: tokens, statePath: statePath, holdMs: holdMs, gapMs: gapMs, json: json)

        case "hold":
            var buttons: [String] = []
            var lt: Double? = nil
            var rt: Double? = nil
            var lx: Double? = nil
            var ly: Double? = nil
            var rx: Double? = nil
            var ry: Double? = nil
            var i = 0
            while i < rest.count {
                let a = rest[i]
                switch a {
                case "--json": json = true; i += 1
                case "--state":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing path for --state") }
                    statePath = rest[i + 1]; i += 2
                case "--lt":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --lt")
                    }
                    lt = v; i += 2
                case "--rt":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --rt")
                    }
                    rt = v; i += 2
                case "--lx":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --lx")
                    }
                    lx = v; i += 2
                case "--ly":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --ly")
                    }
                    ly = v; i += 2
                case "--rx":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --rx")
                    }
                    rx = v; i += 2
                case "--ry":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --ry")
                    }
                    ry = v; i += 2
                default:
                    if a.hasPrefix("-") {
                        throw VulmetCLICommandError.usage("Unknown option for gamepad hold: \(a)")
                    }
                    _ = try VirtualGamepadButton.parseMask(a)
                    buttons.append(a)
                    i += 1
                }
            }
            if buttons.isEmpty && lt == nil && rt == nil && lx == nil && ly == nil && rx == nil && ry == nil {
                throw VulmetCLICommandError.usage("gamepad hold requires buttons and/or axis options")
            }
            return .gamepadHold(buttons: buttons, statePath: statePath, lt: lt, rt: rt, lx: lx, ly: ly, rx: rx, ry: ry, json: json)

        case "stick":
            var lt: Double? = nil
            var rt: Double? = nil
            var lx: Double? = nil
            var ly: Double? = nil
            var rx: Double? = nil
            var ry: Double? = nil
            var holdMs: Int? = nil
            var i = 0
            while i < rest.count {
                let a = rest[i]
                switch a {
                case "--json": json = true; i += 1
                case "--state":
                    guard i + 1 < rest.count else { throw VulmetCLICommandError.usage("Missing path for --state") }
                    statePath = rest[i + 1]; i += 2
                case "--hold-ms":
                    guard i + 1 < rest.count, let v = Int(rest[i + 1]), v > 0 else {
                        throw VulmetCLICommandError.usage("Invalid integer for --hold-ms")
                    }
                    holdMs = v; i += 2
                case "--lt":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --lt")
                    }
                    lt = v; i += 2
                case "--rt":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --rt")
                    }
                    rt = v; i += 2
                case "--lx":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --lx")
                    }
                    lx = v; i += 2
                case "--ly":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --ly")
                    }
                    ly = v; i += 2
                case "--rx":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --rx")
                    }
                    rx = v; i += 2
                case "--ry":
                    guard i + 1 < rest.count, let v = Double(rest[i + 1]) else {
                        throw VulmetCLICommandError.usage("Invalid number for --ry")
                    }
                    ry = v; i += 2
                default:
                    throw VulmetCLICommandError.usage("Unknown option for gamepad stick: \(a)")
                }
            }
            if lt == nil && rt == nil && lx == nil && ly == nil && rx == nil && ry == nil {
                throw VulmetCLICommandError.usage("gamepad stick requires at least one of --lx/--ly/--rx/--ry/--lt/--rt")
            }
            return .gamepadStick(statePath: statePath, lx: lx, ly: ly, rx: rx, ry: ry, lt: lt, rt: rt, holdMs: holdMs, json: json)

        default:
            throw VulmetCLICommandError.usage("Unknown gamepad subcommand: \(sub)")
        }
    }
}
