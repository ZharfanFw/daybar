# daybar

Local-first daily activity tracker for **Noctalia Shell v5+** (`plugin_api = 43`).
Track daily study and work sessions from the top bar with native stacked daily
and weekly bars, per-activity and global tracking streaks with a GitHub-style
rolling heatmap, past-day editing, manual time entry, and nightly PNG recap
exports (`YYYY-MM-DD.png` / `YYYY-WXX.png`).

![daybar preview](thumbnail.webp)

## Screenshots

| Daily panel (`Day`) | Weekly panel (`Week`) |
| --- | --- |
| ![daybar Day panel](docs/day.png) | ![daybar Week panel](docs/week.png) |

| Streak heatmap (`Streak`) | Exported daily recap (`YYYY-MM-DD.png`) |
| --- | --- |
| ![daybar Streak heatmap](docs/streak.png) | ![daybar daily export card](docs/export-day.png) |

| Exported weekly recap (`YYYY-WXX.png`) |
| --- |
| ![daybar weekly export card](docs/export-week.png) |

## Plugin

| Field | Value |
| --- | --- |
| ID | `zharfanfw/daybar` |
| Entries | Bar widget: `widget`; panel: `panel`; service: `exporter` |

## Requirements

- Install `rsvg-convert` (`librsvg`) on `PATH` to rasterize daily and weekly recap cards into crisp `@2x` PNG images. If `rsvg-convert` is unavailable, `daybar` falls back to saving vector SVG cards.

## Usage

### Install from Git (custom source)

Clone this repository into a local plugins directory (each plugin lives in its own subfolder under a source path):

```sh
mkdir -p ~/.local/share/noctalia-local-plugins
git clone https://github.com/ZharfanFw/daybar.git ~/.local/share/noctalia-local-plugins/daybar

noctalia msg plugins source add local path ~/.local/share/noctalia-local-plugins
noctalia msg plugins update local
noctalia msg plugins enable zharfanfw/daybar
```

Then open **Settings → Bar**, choose a section (`left`, `center`, or `right`), and add **`zharfanfw/daybar:widget`**.

To update later:

```sh
git -C ~/.local/share/noctalia-local-plugins/daybar pull
noctalia msg plugins disable zharfanfw/daybar
noctalia msg plugins enable zharfanfw/daybar
```

### Toggle the panel via IPC or keybind

```sh
noctalia msg panel-toggle zharfanfw/daybar:panel
# Or open directly on a specific tab:
noctalia msg panel-open zharfanfw/daybar:panel week
noctalia msg panel-open zharfanfw/daybar:panel streak
```

Example Niri binding:

```kdl
Mod+Shift+T { spawn "noctalia" "msg" "panel-toggle" "zharfanfw/daybar:panel"; }
```

### Auto-export daily recap images

1. Set **Export folder** in **Settings → Plugins → daybar**.
2. Inside the panel, toggle **`Auto 23:59`** to **ON**.
3. The background `exporter` service saves `YYYY-MM-DD.png` at **`23:59`** local time (live snapshot without interrupting running sessions) and automatically catches up any past days in `daily_logs` that were missed or edited later.
4. Click **`Export day`** in `Day` mode (or **`Export week`** in `Week` mode) anytime to immediately save the currently viewed recap card.

### Controls

| Context | Action | Result |
| --- | --- | --- |
| Bar widget (`widget`) | Left click | Toggle the `daybar` panel |
| Bar widget (`widget`) | Right click | Pause / resume active session (opens panel if idle) |
| Panel (`panel`) | `Day` / `Week` / `Streak` | Switch between single-day stacked bar, Monday–Sunday weekly overview, and the rolling 18-week GitHub-style streak heatmap (click any day row/cell to open it) |
| Panel (`panel`) | `<` / `Today` (`Now`) / `>` | Browse past days, weeks, or 18-week heatmap windows and jump back to the latest |
| Panel (`panel`) | Click activity | Select activity (stops and commits previous session if switching on today) |
| Panel (`panel`) | `start` / `resume` | Start or resume selected activity (today only) |
| Panel (`panel`) | `pause` | Commit elapsed seconds and pause current session |
| Panel (`panel`) | `stop` | Commit elapsed seconds and return to `IDLE` |
| Panel (`panel`) | `refresh` (reset) | Reset the selected activity on the viewed day to `0s` (with inline confirmation) |
| Panel (`panel`) | `+ activity` | Add a new activity (max 8, case-insensitive unique) |
| Panel (`panel`) | `+ time` | Log manual duration to the selected activity on the viewed day (`45`, `45m`, `55m 39s`, `1h 30m`, `1:30`, `0:55:39`, `90s`) with one-click `Undo` |
| Panel (`panel`) | `target` | Set optional daily minimum target for the selected activity (`0`/`clear` removes it); used for that activity's streak threshold (otherwise any `> 0s` counts) |
| Panel (`panel`) | `pencil` | Rename activity inline while keeping its logs, target, streak, and active session intact |
| Panel (`panel`) | `×` | Remove activity (inline confirmation, commits if active) |
| Panel (`panel`) | `Auto 23:59` | Toggle automatic nightly + catch-up image export |
| Panel (`panel`) | `Export day` / `Export week` | Immediately export the viewed day or week recap card |

## Settings

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `export_dir` | `folder` | `""` | Directory where daily and weekly recap images (`YYYY-MM-DD.png` / `YYYY-WXX.png`) are saved. |

## Notes

- **Network requests:** None.
- **External processes:** Spawns `rsvg-convert` (argv array, no shell) only when exporting a recap card to convert the generated SVG into PNG. Falls back to saving SVG directly if unavailable.
- **Filesystem writes:** `data.json` and `export_state.json` (plus temporary `.tmp` / `export_<name>.svg` files) inside `noctalia.pluginDataDir()`, and `YYYY-MM-DD.png` / `YYYY-WXX.png` (or `.svg` fallback) inside `export_dir`.
- **Restart-safe & midnight-aware:** Active sessions persist Unix epoch timestamps in `data.json`, so reloading Noctalia or Niri never resets a running timer. Sessions crossing local midnight (`00:00`) split automatically across `daily_logs` entries.
- **License:** MIT — see [LICENSE](LICENSE).
