# WineCX Patch Queue Directory

本目录用于存放按序编号的 `.patch` 文件（例如 `0001-msync-lock-fix.patch`、`0002-kernelbase-flsgetvalue2.patch`、`0003-win32u-vulkan-portability.patch`、`0004-quartz-vmr7-compat.patch`）。

## 约定

1. 补丁文件必须以 `.patch` 或 `.diff` 结尾，脚本会按字典序（`LC_ALL=C sort`）依次校验与应用。
2. 补丁默认使用 `git apply`（在 Git 仓库内）或 `patch -p1`（在纯源码压缩包目录内）应用。
3. 正式应用前建议先运行预演校验：

```bash
./scripts/winecx-patch/apply-patches.sh \
  --repo /path/to/wine-source \
  --patch-dir scripts/winecx-patch/patches \
  --dry-run
```

4. 如需为路线 1（Wine 12 RC Rebase）与路线 2（CrossOver 26.3 叠加）分别维护补丁，可在各自子目录存放并通过 `--patch-dir` 显式指定。
