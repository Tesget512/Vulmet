# Vulmet Mainstream Daily Features Roadmap (M1-M6)

Base commit: `5d426ab` on branch `codex/fix-crash-steam-electron-fonts-hud`

## Milestones

- [x] **M1**: 容器「运行命令 / 临时运行…」+ 拖放 `.exe`/`.msi`/`.bat` + Finder 打开方式优化（对齐 CrossOver / Whisky `FileOpenView`）
- [x] **M2**: 容器实时进程管理器（对齐 Whisky `RunningProcessesView`）
- [x] **M3**: 游戏库主流日常体验升级（收藏置顶、排序、游玩时长、Steam 封面 / 自定义封面、快速打开存档目录）
- [x] **M4**: 可视化启动调优（`WineSyncMode`、虚拟桌面预设、帧率上限）与完整启动命令预览
- [x] **M5**: 容器安全重命名、外置盘 Prefix 导入挂载与 `.tar.gz` 归档备份/恢复
- [x] **M6**: macOS 菜单栏常驻快捷控制 + 应用内 GitHub Releases 更新检查

## Progress Log

- Baseline verified: `swift test` 204 executed (2 skipped, 0 failures), GPU `recoveryCount=0`, CrossOver untouched.
- M1 completed: Added `RunCommandRouting.swift`, `RunCommandSheet.swift`, `IncomingFileActionSheet.swift`, container row & overview card drag-and-drop, `.bat`/`.cmd` Finder document registration, and `RunCommandRoutingTests` (210 tests, 0 failures, 0 warnings).
- M2 completed: Added `ContainerProcessMonitor.swift` (`KERN_PROCARGS2` prefix-accurate enumeration & single-PID safe termination), `ContainerProcessesSheet.swift` (0 Hz when closed, single-process kill without touching Steam), overview entry button, and `ContainerProcessMonitorTests` (214 tests, 0 failures, 0 warnings).
- M3 completed: Added backward-compatible `LibraryItem` fields (`isFavorite`, `totalPlayTimeSeconds`, `customCoverPath`, `steamAppID`), `LibraryEnhancements.swift` (sorting, playtime accumulation/formatting, save-dir locator, async Steam cover cache), library header sort picker, favorite star & cover banner, save-dir shortcuts, and `LibraryEnhancementsTests` (219 tests, 0 failures, 0 warnings).
- M4 completed: Added `LaunchTuning.swift` (`WineSyncMode`, `VirtualDesktopPreset`, `FrameRateCapPreset`, `LaunchCommandPreviewBuilder`), wired `syncMode` & `DXVK_FRAME_RATE` into `WineLaunchEnvironment` & `DirectWineLauncher`, upgraded `EditLibraryItemSheet` with visual tuning & copyable effective command preview, and added `LaunchTuningAndPreviewTests` (224 tests, 0 failures, 0 warnings).
- M5 completed: Added `ExternalPrefixRegistry.swift` (safe rename, external SSD mount/unmount with zero-delete guard), `PrefixArchiveManager.swift` (`.tar.gz` export skipping `dosdevices` & caches, strict traversal/escaping-symlink validation on import, `dosdevices/c:` & `z:` rebuild), container UI entry points & sheets, and `PrefixArchiveAndExternalMountTests` (229 tests, 0 failures, 0 warnings).
- M6 completed: Added `AppUpdateAndMenuBar.swift` (SemVer parser/comparator, GitHub Releases evaluator, menu-bar snapshot & title truncation), `VulmetMenuBarView.swift` (`MenuBarExtra` toggleable from General Settings, recent 5 games, running stops, HUD mode switcher, raise window), on-demand `Tesget512/Vulmet` GitHub update check with proxy fallback in `GeneralSettingsView`, and `AppUpdateAndMenuBarTests` (232 tests, 0 failures, 0 warnings).
