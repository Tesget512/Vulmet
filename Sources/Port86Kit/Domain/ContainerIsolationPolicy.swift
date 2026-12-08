import Foundation

/// Enforces strict data isolation between Wine containers.
/// Steam-managed items and executables installed inside a container's `drive_c/`
/// (including `C:\Port86Apps`, `C:\Program Files`, etc.) are strictly bound to their
/// container slot and cannot be rebound to a different container.
public enum ContainerIsolationPolicy {
    public static func canRebindContainer(
        exePath: String,
        currentPrefix: String,
        isSteamProduct: Bool
    ) -> Bool {
        if isSteamProduct {
            return false
        }

        let trimmedExe = exePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedExe.isEmpty else {
            return true
        }

        // Any Windows C: drive path resolves directly inside the container's drive_c/.
        if isWindowsCDrivePath(trimmedExe) {
            return false
        }

        // Resolve Windows Z: drive paths to POSIX host paths before checking containment.
        let posixCandidate: String
        if let mappedFromZ = mapWindowsZDriveToPosix(trimmedExe) {
            posixCandidate = mappedFromZ
        } else {
            posixCandidate = trimmedExe
        }

        let standardizedExe = URL(fileURLWithPath: posixCandidate).standardizedFileURL.path
        let lowerExe = standardizedExe.lowercased()

        // Any executable residing inside a container's drive_c/ tree is container-bound.
        if lowerExe.contains("/drive_c/") || lowerExe.hasSuffix("/drive_c") {
            return false
        }

        let trimmedPrefix = currentPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrefix.isEmpty {
            let stdPrefix = URL(fileURLWithPath: trimmedPrefix, isDirectory: true).standardizedFileURL.path
            let prefixBoundary = stdPrefix.hasSuffix("/") ? stdPrefix : (stdPrefix + "/")
            if standardizedExe.lowercased().hasPrefix(prefixBoundary.lowercased()) {
                return false
            }
        }

        return true
    }

    public static func lockedExplanation(isChinese: Bool) -> String {
        if isChinese {
            return "容器之间的数据（C 盘、注册表、存档、运行库）相互独立；上方可随时切换或继承 Wine 引擎，如需更换容器请在目标容器中重新安装或导入。"
        }
        return "Container data (C: drive, registry, saves, and runtimes) is isolated per container. You can switch or inherit the Wine engine above at any time; to move to another container, reinstall or import the app in the target container."
    }

    public static func portableRebindHint(isChinese: Bool) -> String {
        if isChinese {
            return "提示：更换容器后，新容器中的存档、注册表与运行库将与原容器完全独立。"
        }
        return "Note: Switching containers keeps saves, registry entries, and runtimes completely isolated from the previous container."
    }

    private static func isWindowsCDrivePath(_ path: String) -> Bool {
        guard path.count >= 2 else { return false }
        let chars = Array(path)
        let first = chars[0]
        let second = chars[1]
        guard (first == "C" || first == "c"), second == ":" else { return false }
        if chars.count == 2 { return true }
        let third = chars[2]
        return third == "\\" || third == "/"
    }

    private static func mapWindowsZDriveToPosix(_ path: String) -> String? {
        guard path.count >= 3 else { return nil }
        let chars = Array(path)
        guard (chars[0] == "Z" || chars[0] == "z"), chars[1] == ":" else { return nil }
        let rest = String(chars[2...]).replacingOccurrences(of: "\\", with: "/")
        return rest.hasPrefix("/") ? rest : ("/" + rest)
    }
}
