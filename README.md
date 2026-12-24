# pietime (Noctalia v5 Plugin)

Local-first daily activity tracker plugin for **Noctalia Shell v5+** (`plugin_api = 31`, Luau + declarative UI + dynamic SVG pie chart).

## Features

- **Bar Widget (`widget.luau`)**: Shows status icon (`play` / `pause` / `stop`), active activity name, and live `HH:MM:SS` timer.
  - **Left click**: Toggle the 2-column panel.
  - **Right click**: Quick pause / resume active session.
  - Polls every 1s only while `RUNNING` (15s when `PAUSED`/`IDLE`) and syncs immediately via `noctalia.state`.
- **Panel (`panel.luau`)**:
  - **Left column**: Proportional pie chart rendered dynamically as SVG with theme-harmonized Noctalia palette colors (`noctalia.getColor`), automatic contrast-safe labels for slices ≥ 5% (and ≥ 24°), plus a compact legend for smaller slices.
  - **Right column**:
    - `+ add activities` inline input (max 8 activities, duplicate/empty validation).
    - `start` / `resume`, `pause`, `stop` controls with deterministic state machine.
    - Selectable activity list with clear active highlight, today's duration per item, and inline remove confirmation (`×`).
- **Deterministic & Restart-Safe**:
  - Persists to `noctalia.pluginDataDir()/data.json` using atomic temp-file writes and Unix epoch timestamps.
  - Commits elapsed seconds on `pause`, `stop`, and activity switches—zero double-counting and automatic splitting across local midnight (`00:00`).
  - Zero external runtime dependencies (no Python, no `timew`, no subprocesses).

## Project Structure

```text
pietime/
├── plugin.toml        # Noctalia v5 manifest (widget + panel)
├── widget.luau        # Top bar widget entry
├── panel.luau         # 2-column panel UI entry
├── lib/
│   └── tracker.luau   # Shared state machine, JSON storage, midnight split, SVG generator
└── README.md
```

## Local Install & Test

Register this directory as a local plugin source and enable it:

```bash
noctalia msg plugins source add dev path /home/zharfanfw/documents/my-project/pie-time
noctalia msg plugins enable zharfan/pietime
```

Add the widget `zharfan/pietime:widget` to your Noctalia bar layout in your config/widget picker.

To open or toggle the panel manually via IPC (e.g. Niri keybind):

```bash
noctalia msg panel-toggle zharfan/pietime:panel
```

## Lint

```bash
noctalia plugins lint .
```
