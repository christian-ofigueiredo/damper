# Damper

Native macOS 27 Liquid Glass menu bar monitor that catches and stops battery- and memory-draining processes — correlating real discharge wattage, AppleSMC total power, IOReport GPU power, kernel RAM/Swap/Memory Pressure, parent-app energy & memory rollups, idle/interrupt wakeups, per-PID GPU %, sleep-blocking power assertions, 7-day SQLite history, an optional opt-in `SMAppService.daemon` helper, and a local CLI + stdio MCP server.

> Currently at **v0.5.0 (Milestone 5)**: installed at `/Applications/Damper.app` + `~/.local/bin/damper` (`damper mcp` for agents).

## Highlights

- **Rootless Hybrid by default (zero passwords):** native `AppleSmartBattery`, `AppleSMC` (`PSTR`/`PDTR`), `IOReport` GPU power, `host_statistics64` + `vm.swapusage` + `kern.memorystatus_vm_pressure_level` RAM & Swap breakdown, `IOAccelerator` per-PID GPU %, `IOPM` sleep-assertion attribution, and `libproc` `proc_pid_rusage` with adaptive `/bin/ps` fallback for system UIDs.
- **Native macOS 27 Liquid Glass UI:** pre-warmed `NSGlassEffectView` panel (**Now** · **Memory** · **History** · **Sleep**), 60-minute Swift Charts sparkline, stacked Activity Monitor-accurate RAM composition bar (App · Wired · Compressed · Cached · Swap · Pressure), optional **Icon + Watts + RAM** menu bar readout, and an on-demand **7-day Power, Memory & Battery History** window (`⌘1`) with scrubbable **Power & Battery** and **Memory & Swap** charts + **Energy / Memory** consumer rankings.
- **Graduated safe intervention:** Pause / Resume (`SIGSTOP`/`SIGCONT` with auto-resume on quit), graceful Quit, two-step confirmed Force Quit, `launchd KeepAlive` respawn warnings, and hard guardrails on protected core macOS daemons (`WindowServer`, `kernel_task`, `launchd`, `loginwindow`, etc.).
- **Optional Deep System Helper (`SMAppService.daemon`):** strictly opt-in under **Settings → Helper & CLI**. Enforces Apple code-signing requirements (`NSXPCConnection.setCodeSigningRequirement`) pinning both Bundle Identifier (`com.christianfigueiredo.damper` / `com.christianfigueiredo.damper.cli`) and Team ID on every XPC peer, adds native `proc_pid_rusage` wakeups/s on root/system PIDs with zero `/bin/ps` spawning, and exposes only a hardcoded 3-service safe restart allowlist (`coreaudiod`, `mds_stores`, `bluetoothd`).
- **First-class CLI & stdio MCP server (`damper mcp`):** zero embedded AI; 13 JSON-RPC 2.0 tools so agents (Antigravity, Claude Code) can diagnose battery or RAM pressure and safely act on runaway processes.

## Build, install & test

```bash
./scripts/make-app.sh --install   # builds, signs inside-out, installs /Applications/Damper.app & links ~/.local/bin/damper
./scripts/make-app.sh --check     # builds isolated build/Damper Check.app for 2x visual checks
swift test
```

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
damper helper status | restart <coreaudiod|mds_stores|bluetoothd>
damper pause <pid>
damper resume <pid> | --all
damper paused
damper quit <pid>
damper kill <pid> --force
damper mcp                        # stdio JSON-RPC 2.0 MCP server (13 tools)
```

## Registering the MCP server

```bash
# Claude Code
claude mcp add damper -- /Applications/Damper.app/Contents/Helpers/damper mcp
```

## License

MIT — see [LICENSE](LICENSE).
