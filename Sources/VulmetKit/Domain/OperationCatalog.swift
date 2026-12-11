import Foundation

public struct OperationRequest: Equatable, Sendable {
    public let kind: OperationKind
    public let title: String
    public let cancellable: Bool

    public init(kind: OperationKind, title: String, cancellable: Bool) {
        self.kind = kind
        self.title = title
        self.cancellable = cancellable
    }
}

public enum OperationCatalog {
    public static func infer(arguments: [String]) -> OperationRequest {
        let command = arguments.first ?? ""
        let subcommand = arguments.dropFirst().first ?? ""
        if command == "prefix" {
            if arguments.contains("install-app") {
                return OperationRequest(
                    kind: .appInstall,
                    title: "安装 Windows 应用",
                    cancellable: true
                )
            }
            if subcommand == "init" {
                return OperationRequest(
                    kind: .containerInit,
                    title: "初始化容器",
                    cancellable: true
                )
            }
            if subcommand == "clone" {
                return OperationRequest(
                    kind: .containerClone,
                    title: "克隆容器",
                    cancellable: false
                )
            }
            if subcommand == "cjk-fonts"
                || subcommand == "font-smooth"
                || subcommand == "fonts" {
                return OperationRequest(
                    kind: .fontSetup,
                    title: "配置容器字体",
                    cancellable: true
                )
            }
            if subcommand == "winetricks"
                || subcommand == "kill-redist"
                || subcommand == "vc-reg" {
                return OperationRequest(
                    kind: .runtimeRepair,
                    title: "修复容器运行库",
                    cancellable: true
                )
            }
            return OperationRequest(
                kind: .containerConfig,
                title: "更新容器配置",
                cancellable: true
            )
        }
        if command == "steam" {
            if subcommand == "install" {
                return OperationRequest(
                    kind: .steamInstall,
                    title: "安装 Steam",
                    cancellable: true
                )
            }
            if subcommand == "patch-webhelper" {
                return OperationRequest(
                    kind: .steamRepair,
                    title: "修复 Steam 兼容层",
                    cancellable: false
                )
            }
            if subcommand == "launch" {
                return OperationRequest(
                    kind: .steamLaunch,
                    title: "启动 Steam",
                    cancellable: true
                )
            }
            return OperationRequest(
                kind: .steamSync,
                title: "同步 Steam",
                cancellable: false
            )
        }
        if command == "layers" {
            return OperationRequest(
                kind: .graphicsLayer,
                title: "更新图形转译层",
                cancellable: true
            )
        }
        if command == "cache" {
            return OperationRequest(
                kind: .cacheMaintenance,
                title: "维护着色器缓存",
                cancellable: false
            )
        }
        return OperationRequest(
            kind: .runtimeInstall,
            title: "更新运行时",
            cancellable: true
        )
    }
}
