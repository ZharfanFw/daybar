# daybar

Local-first daily activity tracker for **Noctalia Shell v5+** (`plugin_api = 43`).
Track daily study and work sessions from the top bar with a 100% native stacked
bar chart, manual time entry, and automatic nightly recap image exports
(`YYYY-MM-DD.png`) so you never miss a day.

![daybar preview](thumbnail.webp)

## Plugin

| Field | Value |
| --- | --- |
| ID | `zharfanfw/daybar` |
| Entries | Bar widget: `widget`; panel: `panel`; service: `exporter` |

## Requirements

- Install `rsvg-convert` (`librsvg`) on `PATH` to rasterize daily recap cards into crisp `@2x` PNG images. If `rsvg-convert` is unavailable, `daybar` falls back to saving vector SVG cards (`YYYY-MM-DD.svg`).

## Usage

### Enable and add to the bar

1. Enable **daybar** (`zharfanfw/daybar`) in **Settings → Plugins**.
2. Open **Settings → Bar**, choose a section (`left`, `center`, or `right`), and add **`zharfanfw/daybar:widget`**.

For local development:

```sh
mkdir -p ~/.local/share/noctalia-local-plugins
ln -sfn /path/to/daybar ~/.local/share/noctalia-local-plugins/daybar

noctalia msg plugins source add dev path ~/.local/share/noctalia-local-plugins
noctalia msg plugins update dev
noctalia msg plugins enable zharfanfw/daybar
```

### Toggle the panel via IPC or keybind

```sh
noctalia msg panel-toggle zharfanfw/daybar:panel
```

Example Niri binding:

```kdl
Mod+Shift+T { spawn "noctalia" "msg" "panel-toggle" "zharfanfw/daybar:panel"; }
```

### Auto-export daily recap images

1. Set **Export folder** in **Settings → Plugins → daybar**.
2. Inside the panel, toggle **`Auto 23:59`** to **ON**.
3. The background `exporter` service saves `YYYY-MM-DD.png` at **`23:59`** local time (using a live snapshot without interrupting running sessions) and automatically catches up any past days in `daily_logs` that were missed while sleeping or powered off.
4. Click **`Export now`** anytime to immediately save today's recap card.

### Controls

| Context | Action | Result |
| --- | --- | --- |
| Bar widget (`widget`) | Left click | Toggle the `daybar` panel |
| Bar widget (`widget`) | Right click | Pause / resume active session (opens panel if idle) |
| Panel (`panel`) | Click activity | Select activity (stops and commits previous session if switching) |
| Panel (`panel`) | `start` / `resume` | Start or resume selected activity |
| Panel (`panel`) | `pause` | Commit elapsed seconds and pause current session |
| Panel (`panel`) | `stop` | Commit elapsed seconds and return to `IDLE` |
| Panel (`panel`) | `refresh` (reset) | Reset the selected activity's total for today back to `0s` (with inline confirmation; past days are preserved) |
| Panel (`panel`) | `+ add activities` | Add a new activity (max 8, case-insensitive unique) |
| Panel (`panel`) | `+ time` | Log manual duration to the selected activity (`45`, `45m`, `55m 39s`, `1h 30m`, `1:30` as `H:MM`, `0:55:39` as `H:MM:SS`, `90s`), with one-click `Undo` feedback |
| Panel (`panel`) | `×` | Remove activity (inline confirmation, commits if active) |
| Panel (`panel`) | `Auto 23:59` | Toggle automatic nightly + catch-up image export |
| Panel (`panel`) | `Export now` | Immediately export today's recap card |

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `export_dir` | `folder` | `""` | Directory where daily recap images (`YYYY-MM-DD.png`) are saved automatically at `23:59` or via `Export now`. |

## Notes

- **Network requests:** None.
- **External processes:** Spawns `rsvg-convert` (argv array, no shell) only when exporting a daily recap card to convert the generated SVG card into PNG. Falls back to saving SVG directly if unavailable.
- **Filesystem writes:** `data.json` and `export_state.json` (plus temporary `.tmp` / `export_<date>.svg` files) inside `noctalia.pluginDataDir()`, and `YYYY-MM-DD.png` (or `.svg` fallback) inside the user-selected `export_dir`.
- **Restart-safe & midnight-aware:** Active sessions persist Unix epoch timestamps in `data.json`, so reloading Noctalia or Niri never resets a running timer. Sessions crossing local midnight (`00:00`) split automatically across `daily_logs` entries.
- **License:** MIT — see [LICENSE](LICENSE).
