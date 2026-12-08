# macOS WineCX Upstream Patching Guide

本文档记录在 macOS (x86_64) 上维护与演进 **WineCX (LGPL-2.1+)** 引擎的两条工程路线、关键补丁职责，以及使用仓库内置工具链 `scripts/winecx-patch/` 复现拉取、打补丁和打包为 Port86 一键可导入引擎包的完整流程。

---

## 1. 两条上游补丁路线及取舍

### 路线 1：将 CrossOver 26.3 LGPL 补丁集 Rebase 到上游新 Wine（如 `11.23` / `12.0-rc1`）

参考社区 `dappermint/winecx-gptk` 等 macOS WineCX 移植实践，将 CrossOver 26.3 开源补丁集按模块拆分并 Rebase 到最新上游 Wine（`11.23`、`12.0-rc1` 及后续版本）：

- **核心补丁模块**：
  1. **`msync` 同步原语**：`server/msync.c`、`dlls/ntdll/unix/msync.c` 与 Wineserver Mach 信号量通信路径（显著降低 macOS 下的同步开销，并支撑 `WINEMSYNC=1`）。
  2. **D3DMetal ABI 钩子**：`dlls/winemac.drv/`（Metal surface/layer 桥接）、`dlls/ntdll/`（共享句柄/内存映射支持）以及 `d3dkmt` 相关入口，保证 `D3DMetal-x86` 的 `winemetal.so` 与 `d3d12.dll` 可正确初始化。
  3. **跨进程渲染与客户端桥接**：面向 Steam CEF / 多进程窗口合成与 Direct Syscall 兼容的 macOS 驱动补丁。
- **优势**：
  - 直接获得上游 Wine 11.23 / 12.0 的新特性（新版 WoW64 完善、更新的 `win32u` / Vulkan 扩展、上游最新 Win32 API 实现）。
- **成本与风险**：
  - 每逢上游重构 `ntdll`、`server` 或 `winemac.drv` 内部结构时，冲突解决与 ABI 回归验证工作量较大，适合周期性大版本基线升级。

### 路线 2：在 CrossOver 26.3 源码基线上叠加定向多媒体与兼容性补丁

保持 CrossOver 26.3（Wine 11.0-cx26.3）作为稳定主基线，原生保留完整的 `msync`、D3DMetal ABI 与 Steam 跨进程桥接，并向上叠加小粒度、易回滚的补丁队列：

- **典型叠加补丁**：
  1. **`msync` 锁竞争与边界条件修复**：针对高频线程唤醒与特定引擎长时运行时的竞争问题做局部修补。
  2. **新 Win32 API 补齐（如 `FlsGetValue2`）**：解决新版游戏引擎/反作弊/运行时库依赖的较新 `kernelbase` / `ntdll` 导出函数。
  3. **`win32u` Vulkan Portability 兼容补丁**：减少 macOS Vulkan ICD（如 AccelVK RADV / MoltenVK）在 `win32u` 侧的表面/扩展探测异常。
  4. **多媒体链路补丁（参考 GE-Proton Quartz / VMR7 / Media Foundation 实践）**：改善依赖 DirectShow / Quartz / VMR7 或 GStreamer 管线的日系视觉小说与过场动画播放表现。
- **优势**：
  - 与现有 Port86 容器和 D3DMetal-x86 / AccelVK 图形层保持最高 ABI 一致性；补丁冲突面小、构建和回归验证成本可控。
- **成本与风险**：
  - 上游 Wine 12 的架构级改动需要按需 cherry-pick，无法自动整包跟随上游每周开发版。

### 路线对比小结

| 维度 | 路线 1（Rebase 至 Wine 11.23 / 12.0 RC） | 路线 2（CrossOver 26.3 基线叠加补丁） |
| --- | --- | --- |
| 基线版本 | 上游 `wine-11.23` / `wine-12.0-rc1` | CrossOver 26.3 FOSS (`11.0-cx26.3`) |
| `msync` / D3DMetal ABI | 需随上游变动持续 Rebase | 原生就绪，零基线破坏 |
| 上游新 API 覆盖 | 完整跟随上游 | 按需 cherry-pick |
| 维护工作量 | 较高（大版本冲突处理） | 较低（补丁队列清晰可控） |
| Port86 集成方式 | 打包为 `winecx-patched-<tag>-macos-x64.tar.xz` 一键导入 | 同左，自动写入 `port86-engine.json` 能力标记 |

---

## 2. 仓库内可复现工具链（`scripts/winecx-patch/`）

工具链位于 `scripts/winecx-patch/`，不会干扰 `swift build` / `swift test`：

1. **`fetch-sources.sh`**：拉取上游 `wine-12.0-rc1`（或任意 tag）或 CrossOver 26.3 FOSS 源码，默认自动探测并兼容本地代理 `http://127.0.0.1:7890`。
2. **`apply-patches.sh`**：按字母/编号顺序校验（`git apply --check` 或 `patch --dry-run`）并应用指定补丁目录中的 `*.patch` 文件。
3. **`package-port86-engine.sh`**：将已编译完成的 Wine 安装树（以及可选 `frameworks` 目录）打包为 Port86 可直接导入的：
   - `winecx-patched-<tag>-macos-x64.tar.xz`
   - `winecx-patched-<tag>-macos-x64.tar.xz.sha256`
   - 随包内嵌与同级输出的 `port86-engine.json` 元数据（包含 `channel: "winecx-patched"`、`supports_msync`、`supports_d3dmetal_abi`、`has_gstreamer` 等字段）。

---

## 3. 快速使用示例

```bash
# 1. 拉取源码（支持 --dry-run 预检与本地代理）
./scripts/winecx-patch/fetch-sources.sh --source upstream-wine --ref wine-12.0-rc1 --dest /tmp/wine-src --dry-run
./scripts/winecx-patch/fetch-sources.sh --source crossover-26.3 --dest /tmp/cx-src --dry-run

# 2. 校验并应用补丁队列
./scripts/winecx-patch/apply-patches.sh --repo /tmp/cx-src --patch-dir scripts/winecx-patch/patches --dry-run

# 3. 将编译完成的 Wine 树打包为 Port86 一键导入包
./scripts/winecx-patch/package-port86-engine.sh \
  --wine-tree /tmp/wine-install \
  --tag 12.0-rc1-cx1 \
  --out-dir dist/engines \
  --dry-run
```

生成 `winecx-patched-<tag>-macos-x64.tar.xz` 后，在 Port86 打开 **设置 → Wine 引擎 → 导入本地** 选择该压缩包，即可自动读取 `wine --version` 与 `port86-engine.json` 并展示对应能力徽章（`msync`、`D3DMetal`、`Vulkan Portability`、`GStreamer`、`RC`）。
