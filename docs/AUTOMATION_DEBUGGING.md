# Vulmet Automation & Debugging Guide (`vulmet-cli` & Virtual Gamepad)

`Vulmet.app` ships a signed headless automation & debugging CLI at:

```sh
/Applications/Vulmet.app/Contents/MacOS/vulmet-cli
```

Built-in virtual XInput gamepad DLLs (`xinput1_3.dll`, `xinput1_4.dll`, `xinput9_1_0.dll`) are compiled from [`scripts/virtual-gamepad/`](../scripts/virtual-gamepad/) and bundled directly inside:

```text
/Applications/Vulmet.app/Contents/Resources/tools/virtual-gamepad/x86_64-windows/
```

This allows automated harnesses and external agents to drive XInput-compatible Windows games and benchmarks cleanly without modifying the game directory, Wine prefix `system32/`, or hijacking the host mouse/cursor.

---

## 1. Quick Reference: `vulmet-cli` Subcommands

| Category | Command | Purpose |
|---|---|---|
| **Workspace & Prefix** | `vulmet-cli status [--json]` | Inspect installed engines, layers (`AccelVK`, `NVIDIA NVK`), prefixes, and live `IOAccelerator` counters |
| | `vulmet-cli library list [--json]` / `show <query>` | List or inspect registered library targets (`id`, `steamAppID`, `title`) |
| | `vulmet-cli prefix ps <prefix> [--json]` | Check running Wine/Steam processes in a prefix (`RESIDUAL_PROCESSES=NONE` check) |
| | `vulmet-cli prefix kill <prefix> [--force] [--json]` | Run `wineserver -k` (and terminate lingering processes with `--force`) |
| | `vulmet-cli prefix sync-gpu <prefix> [--json]` | Sync Display Class GPU registry metadata before launch |
| **Launch & Env** | `vulmet-cli env <query-or-prefix> [flags] [--format shell\|json]` | Print resolved Wine launch command and environment without starting the game |
| | `vulmet-cli launch <query> [flags] [--json]` | Launch a library entry headlessly with backend (`--backend accelvk\|nvidia-nvk`), NVK (`--nvk-dir`, `--nvk-hud`, `--nvk-dlss`, `--no-macdrv-input-shim`), profiling, HUD, FSR 4, and virtual gamepad flags |
| | `vulmet-cli exec --prefix <name> --exe <path> [flags] [-- args...]` | Launch an arbitrary Windows executable inside a prefix |
| **Virtual Gamepad** | `vulmet-cli gamepad status [--state <path>] [--json]` | Verify bundled `"Wine builtin DLL"` XInput DLLs and inspect current state file |
| | `vulmet-cli gamepad reset [--state <path>] [--disconnected] [--json]` | Reset buttons/triggers/sticks to neutral (`connected=true` by default) |
| | `vulmet-cli gamepad press <BTN\|WAIT:ms...> [--state <path>] [--hold-ms 180] [--gap-ms 450]` | Pulse one or more buttons/combos (`A`, `DOWN`, `LB+A`, `WAIT:1500`) |
| | `vulmet-cli gamepad hold [BTN...] [--state <path>] [--lt 0..1] [--rt 0..1] [--lx -1..1] ...` | Hold buttons, triggers, or sticks persistently until cleared or `reset` |
| | `vulmet-cli gamepad stick [--state <path>] [--lx ...] [--ly ...] [--rx ...] [--ry ...] [--lt ...] [--rt ...] [--hold-ms <ms>]` | Set analog sticks/triggers continuously or for a timed `--hold-ms` pulse |
| **Telemetry & Capture** | `vulmet-cli telemetry [--interval 1.0] [--count N] [--csv <path>] [--circuit-breaker] [--json]` | Sample `IOAccelerator` GPU stats (`Device Utilization %`, VRAM, GART, `recoveryCount`) |
| | `vulmet-cli capture --dump-dir <dir> --trigger <path> --out <png> [--10bit] [--timeout 6]` | Trigger AccelVK WSI raw frame dump and decode to lossless PNG |
| **FSR 4 & Cache** | `vulmet-cli probe-fsr4 [--json]` / `vulmet-cli fsr4 status\|prepare\|scan\|apply\|restore` | Inspect GPU FSR 4 tier and manage native/OptiScaler deployment cleanly |
| | `vulmet-cli cache inspect` / `prune-corrupt [--since <epoch>] [--dry-run]` | Inspect or prune 0-byte / window-corrupted shader cache entries |

---

## 2. Virtual Gamepad Workflow (Zero-Invasion XInput Automation)

### Step 1: Verify Toolset Readiness
```sh
/Applications/Vulmet.app/Contents/MacOS/vulmet-cli gamepad status --json
```
Confirm `"installed": true` and every DLL (`xinput1_3.dll`, `xinput1_4.dll`, `xinput9_1_0.dll`) reports `"hasWineBuiltinMarker": true`.

> If developing from a source checkout without running `build-app.sh` yet, build the DLLs locally:
> ```sh
> ./scripts/virtual-gamepad/build-virtual-gamepad.sh --install-tools
> ```
> Alternatively pass `--virtual-gamepad-dir <dir>` or set `VULMET_VIRTUAL_GAMEPAD_DIR`.

### Step 2: Launch Target with `--virtual-gamepad`
Add `--virtual-gamepad <mode>` to `launch` or `exec` (and pass `--log-dir <dir>` so `session.json`, `stdout.log`, `stderr.log`, `wsi_dump/`, `frame_prof.log`, and `gamepad_state.bin` are organized automatically):

```sh
LOG_DIR=/tmp/my_auto_run
/Applications/Vulmet.app/Contents/MacOS/vulmet-cli exec \
  --prefix DailyApps \
  --exe "/path/to/game.exe" \
  --log-dir "$LOG_DIR" \
  --virtual-gamepad xinput13 \
  --virtual-gamepad-trace "$LOG_DIR/xinput_trace.log" \
  --circuit-breaker \
  --detach --wait-swapchain 30 --json
```

When `--log-dir` is provided and `--virtual-gamepad-state` is omitted, the state file automatically defaults to `<log-dir>/gamepad_state.bin` (and is recorded in `session.json` as `"gamepadStateFile"`). Without `--log-dir`, it defaults to `/tmp/vulmet_gamepad_state.bin`.

### Step 3: Drive Game UI with `gamepad press` / `hold` / `stick`
Wait until the game renders an interactive screen (verify via `vulmet-cli capture` rather than guessing), then send controller pulses:

```sh
STATE="$LOG_DIR/gamepad_state.bin"
VCLI="/Applications/Vulmet.app/Contents/MacOS/vulmet-cli"

# Capture current rendered frame to confirm menu/title screen is ready
"$VCLI" capture --dump-dir "$LOG_DIR/wsi_dump" --trigger "$LOG_DIR/dump.trigger" --out "$LOG_DIR/title.png"

# Press A, wait 1.2 s for menu transition, move down, press A
"$VCLI" gamepad press A WAIT:1200 DOWN A --state "$STATE"

# Or hold RT + push left stick forward for 500 ms
"$VCLI" gamepad stick --ly 1.0 --rt 1.0 --hold-ms 500 --state "$STATE"

# Return to neutral or simulate disconnect
"$VCLI" gamepad reset --state "$STATE"
```

Supported button tokens (case-insensitive, combinable with `+`, e.g. `LB+A`):
`A`, `B`, `X`, `Y`, `UP`, `DOWN`, `LEFT`, `RIGHT`, `START`, `BACK`, `LB` (`L1`), `RB` (`R1`), `LS` (`L3`), `RS` (`R3`), `GUIDE`, `NONE`, plus `WAIT:<ms>`.

---

## 3. Mode Selection & Game-Specific Notes

| `--virtual-gamepad` Mode | Staged DLLs | `WINEDLLOVERRIDES` Applied | When to Use |
|---|---|---|---|
| `xinput13` | `xinput1_3.dll` only | `xinput1_3=b;xinput1_4=d` | **UE5 / Steam Overlay titles (e.g., Black Myth: Wukong Benchmark)**: `gameoverlayrenderer64.dll` prefers `xinput1_4.dll` if present; disabling `xinput1_4=d` forces clean routing through `xinput1_3.dll` without touching the game folder. |
| `xinput14` | `xinput1_4.dll` only | `xinput1_4=b` | Titles that strictly require `XInput 1.4` (`XInputGetAudioDeviceIds` / `XInputGetCapabilitiesEx`) while letting `xinput1_3` fall through or stay disabled. |
| `all` | `xinput1_3.dll`, `xinput1_4.dll`, `xinput9_1_0.dll` | `xinput1_3=b;xinput1_4=b;xinput9_1_0=b` | General XInput games where you want all three XInput versions covered. |
| `off` | *(none)* | *(none)* | Explicitly disable virtual gamepad injection. |

### Critical Pitfalls (Do Not Violate)
1. **Do NOT drop un-stamped XInput DLLs directly into a game's `Win64/` directory**: Wine requires `"Wine builtin DLL\0"` at PE offset `0x40` for `=b` overrides, and placing a raw `xinput1_4.dll` inside `Win64/` can trigger anti-tamper / stack buffer failures (`0xc0000409`) in UE5 binaries. Always use `--virtual-gamepad`.
2. **Keep OptiScaler's `OverlayMenu` disabled during automation**: When combining `--virtual-gamepad` with `--fsr4-mode optiscaler`, keep the default `--no-optiscaler-overlay-menu` (`OverlayMenu=false`) so OptiScaler's `OptiInput` hooks do not intercept or swallow XInput events. (`--fsr4-watermark` works independently of `OverlayMenu`.)
3. **Window foreground & ready state**: Many DX12/UE5 titles ignore XInput while unfocused or during splash/shader pre-compilation. Use `vulmet-cli capture` to verify the active screen before firing `gamepad press`.
4. **Protocol & environment details**:
   - The virtual XInput DLLs import **only `KERNEL32.dll`** (zero UCRT/USER32 dependency) and accept a 24-byte little-endian `VGP1` file (`seq`, `buttons`, `left_trigger`, `right_trigger`, `thumb_lx/ly/rx/ry`, `connected`) plus legacy 8-byte `{seq, buttons}` fallback.
   - `VULMET_GAMEPAD_STATE_FILE` and `VULMET_GAMEPAD_TRACE_FILE` automatically convert macOS POSIX paths (`/tmp/...`) to Wine `Z:\tmp\...` paths internally.
   - Optional `VULMET_GAMEPAD_POLL_MS` (default `15`, range `1..500`) tunes DLL file polling cadence.
