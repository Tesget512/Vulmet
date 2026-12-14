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

    public init(
        target: String? = nil,
        prefix: String? = nil,
        exe: String? = nil,
        workingDir: String? = nil,
        accelvkDir: String? = nil,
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
        profile: AutomationProfileConfig = AutomationProfileConfig()
    ) {
        self.target = target
        self.prefix = prefix
        self.exe = exe
        self.workingDir = workingDir
        self.accelvkDir = accelvkDir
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
    }
}

public enum VulmetCLICommand: Equatable, Sendable {
    case version(json: Bool)
    case status(json: Bool)
    case doctor(json: Bool)
    case libraryList(json: Bool)
    case libraryShow(query: String, json: Bool)
    case prefixList(json: Bool)
    case prefixPS(prefix: String, json: Bool)
    case prefixKill(prefix: String, force: Bool, json: Bool)
    case prefixSyncGPU(prefix: String, json: Bool)
    case runtimePrepare(accelvkDir: String?, dllOverlayDir: String?, overlayOutDir: String?, json: Bool)
    case env(options: VulmetLaunchOptions, formatJSON: Bool)
    case launch(options: VulmetLaunchOptions, json: Bool)
    case exec(options: VulmetLaunchOptions, json: Bool)
    case telemetry(intervalSec: Double, count: Int?, csvPath: String?, circuitBreaker: Bool, json: Bool)
    case capture(dumpDir: String, triggerFile: String, outputPNG: String, is10Bit: Bool, timeoutSec: Double, keepRaw: Bool, json: Bool)
    case cacheInspect(json: Bool)
    case cachePruneCorrupt(sinceEpoch: TimeInterval?, untilEpoch: TimeInterval?, dryRun: Bool, json: Bool)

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
      vulmet-cli runtime prepare [--accelvk-dir <dir>] [--dll-overlay-dir <dir>] [--overlay-out <dir>] [--json]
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
      --log-dir <dir>            --frame-prof <path>        --perf-stats
      --wsi-stats                --info-log                 --wsi-dump-dir <dir>
      --wsi-dump-trigger <path>  --wsi-dump-count <n>       --wsi-dump-stride <n>
      --radv-debug <flags>       --vkd3d-debug <level>      --winedebug <flags>
      --disable-rt               --sw-rt                    --env K=V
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
        var json = false
        var i = 0
        while i < rest.count {
            let a = rest[i]
            switch a {
            case "--json":
                json = true
                i += 1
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
        return .runtimePrepare(accelvkDir: accelvkDir, dllOverlayDir: dllOverlayDir, overlayOutDir: overlayOutDir, json: json)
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
            case "--dll-overlay-dir":
                guard i + 1 < args.count else { throw VulmetCLICommandError.usage("Missing value for --dll-overlay-dir") }
                opts.dllOverlayDir = args[i + 1]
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
}
