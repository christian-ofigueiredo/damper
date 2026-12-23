# Damper

Native macOS Liquid Glass menu bar monitor for Apple Silicon that catches and stops battery- and memory-draining processes.

Damper correlates live battery discharge wattage, AppleSMC total system power, IOReport GPU power, kernel RAM/Swap/Memory Pressure, parent-app energy & memory rollups, idle/interrupt wakeups, per-PID GPU %, and `IOPM` sleep-blocking assertions — backed by rolling 7-day SQLite history, an optional opt-in `SMAppService.daemon` helper, and a local CLI + stdio MCP server (`damper mcp`).

<p align="center">
  <img src="docs/screenshots/popover-now.png" alt="Damper Popover — Power & Live Apps" width="320" />
  <img src="docs/screenshots/popover-memory.png" alt="Damper Popover — Memory & Swap" width="320" />
</p>

## Download

Grab the latest Apple-notarized release for **Apple Silicon Macs (M1/M2/M3/M4+, macOS 15.0+, Liquid Glass on macOS 26/27)** from [GitHub Releases](https://github.com/christian-ofigueiredo/damper/releases/latest):

1. Download **`Damper-0.5.4-arm64.dmg`** (or **`Damper-0.5.4-arm64.zip`**).
2. Drag **Damper.app** into **Applications** and open it.
3. Optional — symlink the bundled CLI & MCP binary into your `PATH`:
   ```bash
   mkdir -p ~/.local/bin
   ln -sf /Applications/Damper.app/Contents/Helpers/damper ~/.local/bin/damper
   ```

> `Damper.app`, `Contents/Helpers/damper`, and `Contents/Library/LaunchServices/com.christianfigueiredo.damper.helper` are signed with Developer ID Application, Hardened Runtime, and notarized by Apple.

## Why Damper?

Activity Monitor misses common battery and RAM culprits:
- **Fragmented helpers:** Electron/Chromium/editor apps split load across 10–60 helper PIDs, hiding the parent app's true cost. Damper rolls nested helpers into their host app while keeping Terminal CLI tools separate.
- **Short-lived spikes vanish:** Damper runs in the menu bar at `< 1%` of one core and logs 7 days of local SQLite history, catching runaway processes that spiked and calmed down before you looked.
- **No attribution for system daemons:** Damper resolves `IOPM` sleep blockers (e.g., `coreaudiod` or `runningboardd`) back to the responsible user app and surfaces live AppleSMC Watts + GPU Watts + RAM/Swap Pressure.
- **Graduated, safe intervention:** **Pause / Resume** for a whole app (`SIGSTOP`/`SIGCONT`, automatically resumed on quit), **Quit** and **Force Quit** with a second click to confirm, quitting just one process inside an app, a check that a PID was not reused, `launchd KeepAlive` respawn warnings, and hard guardrails on protected core macOS daemons (`WindowServer`, `kernel_task`, `launchd`, `loginwindow`, etc.).

## Features

- **100% Rootless Hybrid by default (zero passwords):** native `AppleSmartBattery`, `AppleSMC` (`PSTR`/`PDTR`), `IOReport` GPU power, `host_statistics64` + `vm.swapusage` + `kern.memorystatus_vm_pressure_level`, `IOAccelerator` per-PID GPU %, `IOPM` assertions, and `libproc` `proc_pid_rusage` with adaptive `/bin/ps` fallback for non-user UIDs.
- **Measured watts per app:** CPU energy from the kernel's own per-process counter (`rusage_info_v6.ri_energy_nj`) plus each app's share of the GPU's power by GPU time. Screens, idle power and everything else that belongs to no app get their own line instead of being blamed on whoever is running. System processes, whose energy macOS does not report without root, are estimated from CPU time and marked `≈`. Expanding an app lists its busiest processes, with script and project folder names.
- **Native macOS 27 Liquid Glass menu bar panel:** pre-warmed `NSGlassEffectView` panel with **Now** · **Memory** · **History** · **Sleep** tabs, 60-minute Swift Charts sparkline, stacked Activity Monitor-accurate RAM composition bar (`App` · `Wired` · `Compressed` · `Cached` · `Swap` · `Pressure`), and optional **Icon + Watts + RAM** menu bar readout.
- **On-demand 7-day Power, Memory & Battery History window (`⌘1`):** scrubbable dual-band **Power & Battery** and **Memory & Swap** charts, **Energy / Memory** consumer rankings, and **Spikes / Sleep Drain / Actions** logs. Releases its memory when closed.
- **Optional Deep System Helper (`SMAppService.daemon`):** strictly opt-in under **Settings → Helper & CLI**.
  <p align="center">
    <img src="docs/screenshots/settings-helper.png" alt="Damper Settings — Optional SMAppService Helper & CLI" width="440" />
  </p>
  - **Strict XPC security:** every incoming connection enforces `NSXPCConnection.setCodeSigningRequirement` pinning both Bundle Identifier (`com.christianfigueiredo.damper` / `com.christianfigueiredo.damper.cli`) and Team ID.
  - **Least-privilege surface:** read-only `proc_pid_rusage` across system UIDs (native wakeups/s on `WindowServer`, `coreaudiod`, `mds_stores` without spawning `/bin/ps`) + a hardcoded 2-service restart allowlist (`coreaudiod`, `bluetoothd`). Never accepts arbitrary targets or kills critical macOS processes.
- **Local CLI & stdio MCP server (`damper mcp`):** zero embedded AI, zero cloud, zero telemetry; 13 JSON-RPC 2.0 tools for AI agents.

## CLI (`damper`)

```bash
damper status [--json]
damper memory [--limit 12] [--json]
damper top [--window live|1h|6h|24h|7d] [--group app|pid] [--sort energy|cpu|gpu|wakeups|mem] [--json]
damper assertions [--all] [--json]
damper inspect <pid> [--json]
damper record [--interval 5] [--duration 60] [--ignore "DaVinci Resolve,Xcode"]
damper history [--since 6h] [--points 48] [--json]
damper spikes [--since 24h] [--json]
damper sleep-drain [--since 7d] [--json]
damper helper status | restart <coreaudiod|bluetoothd>
damper pause <pid>
damper resume <pid> | --all
damper paused
damper quit <pid>
damper kill <pid> --force
damper mcp                        # stdio JSON-RPC 2.0 MCP server (13 tools)
```

### Registering the MCP server

```bash
# Claude Code
claude mcp add -s user damper -- /Applications/Damper.app/Contents/Helpers/damper mcp
```

Or add to any MCP client config:
```json
{
  "mcpServers": {
    "damper": {
      "command": "/Applications/Damper.app/Contents/Helpers/damper",
      "args": ["mcp"]
    }
  }
}
```

## Build from source

Requires macOS 15+ (Apple Silicon) and Xcode 16+ / Swift 6+.

```bash
git clone https://github.com/christian-ofigueiredo/damper.git
cd damper
swift test
./scripts/make-app.sh --install   # builds, signs with your local Apple Development identity, installs /Applications/Damper.app
```

> Contributors building the optional `SMAppService` helper with their own Apple Team ID can override `defaultTeamID` in `Sources/DamperCore/HelperProtocol.swift` (or `DEVELOPMENT_TEAM` in `project.yml`).

## License

MIT — see [LICENSE](LICENSE).
