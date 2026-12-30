# Schema — Omarchy plugin

Live interactive **SQLite ER-diagram node graph, visual `EXPLAIN QUERY PLAN` debugger, missing foreign-key index detector, and B-Tree storage map** built natively inside `omarchy-shell`.

![Schema live interactive ER Graph showing foreign-key wires, unindexed FK hazards, and animated JOIN path](preview.png)

Point Schema at any local `.sqlite3` / `.db` file (or let it auto-discover databases in your local project directories) to explore tables as draggable glass cards connected by curved Bezier foreign-key wires, immediately flag unindexed foreign keys causing full-table scans, trace live `EXPLAIN QUERY PLAN` traversals directly across the ER graph, and inspect byte-exact B-Tree vs index storage via `dbstat`.

## Install

```bash
omarchy plugin add https://github.com/newtorob/omarchy-schema --enable
```

Verify locally after editing:

```bash
omarchy plugin validate ~/.config/omarchy/plugins/newtorob.schema
```

### Recommended Hyprland keybinding

Add to `~/.config/hypr/bindings.lua` (Omarchy 4 / Hyprland Lua):

```lua
o.bind("SUPER + SHIFT + D", "Open Schema SQLite ER Graph", hl.dsp.exec_cmd("omarchy-shell shell toggle newtorob.schema"))
```

## Three live views (`1`–`3`)

- **`1` ER Graph (Hero view):** Draggable architectural table cards with live row counts, gold `PK` tags, accent `FK` ports, and dashed rose **`NO IDX`** warnings on unindexed foreign keys. Curved Bezier wires flex smoothly as you drag cards, and animated particles trace the exact `JOIN` path from your active query (emerald on indexed hops, rose on full-table scans).
- **`2` Query X-Ray:** Read-only `EXPLAIN QUERY PLAN` debugger for `SELECT` / `WITH` queries. Renders each plan step color-coded by risk (`INDEX HIT` emerald, `TEMP SORT` amber, `FULL SCAN` rose) and generates one-click copyable `CREATE INDEX` fixes for missing foreign-key indexes.
- **`3` Storage Map:** Proportional B-Tree storage breakdown per table (Data vs Indexes via SQLite `dbstat`), freelist/WAL overhead summary, and live `PRAGMA` telemetry (`journal_mode`, `foreign_keys`, `page_size`, `synchronous`).

![Schema Query X-Ray showing read-only EXPLAIN QUERY PLAN and missing index suggestions](docs/query.png)

![Schema Storage Map showing proportional B-Tree data vs index sizes and PRAGMA health](docs/storage.png)

## Built-in Interactive Sandbox + Auto-Discovery

Schema automatically scans common local project folders under `$HOME` (`~/projects`, `~/code`, `~/dev`, `~/work`, `~/src`, `~/rails`, plus an optional custom `dbPath` or `searchRoot` in plugin settings) up to depth 3 for verified SQLite 3 files. When no local database is present—or whenever you want to demo—it includes built-in **Rails 8 App** and **Solid Queue** sandbox schemas.

## Controls

| Key / Gesture | Action |
|---|---|
| `1` `2` `3` | Switch view (`ER Graph`, `Query X-Ray`, `Storage Map`) |
| Drag table card | Rearrange tables live while Bezier FK wires flex |
| Drag canvas / Scroll | Pan large multi-table schemas (`Shift + Scroll` horizontal) |
| Click table card | Inspect **Columns**, **Sample Rows**, and **DDL** in the right panel |
| Click red `MISSING IDX` row | Copy ready-to-run `CREATE INDEX` SQL via `wl-copy` stdin |
| `M` | Toggle highlight on all unindexed foreign keys |
| `J` | Toggle animated query `JOIN` traversal flow |
| `R` | Reset graph layout & center view |
| `C` | Copy selected table DDL to clipboard |
| `Esc` / click outside | Close overlay (cancels any active helper immediately — 0% idle CPU) |

## Bar widget & summon IPC

| Click | Action |
|---|---|
| **Left-click** | Open or close the ER Graph overlay |
| **Right-click** | Open directly to `Query X-Ray` |
| **Middle-click** | Open directly to `Storage Map` |

```bash
omarchy-shell shell toggle newtorob.schema
omarchy-shell shell summon newtorob.schema '{"action":"open","view":"graph"}'
omarchy-shell shell summon newtorob.schema '{"action":"open","view":"query"}'
omarchy-shell shell summon newtorob.schema '{"action":"open","view":"storage"}'
```

## Settings

Configured via `Super + Space → Setup → Plugins` or `~/.config/omarchy/shell.json`:

| Key | Default | Description |
|---|---|---|
| `showLabel` | `true` | Show live table count label beside the 3-node ER glyph |
| `defaultView` | `"graph"` | Opening view (`graph`, `query`, `storage`) |
| `dbPath` | `""` | Optional absolute (or `~/`) path to pin a specific `.sqlite3`/`.db` file |
| `searchRoot` | `""` | Optional extra local directory to scan (up to depth 3, non-symlink) |

## Safety, requirements & privacy

- **Requirements:** Omarchy 4 (`omarchy-shell` / Quickshell), Hyprland, Python 3 (stdlib `sqlite3` only, zero third-party packages), and `wl-clipboard` (`wl-copy`, included in Omarchy).
- **Lock-aware, identity-bound triple read-only SQLite lock:** Every database file and any existing `-wal`/`-shm`/`-journal` sidecars are opened via `dir_fd` + `O_RDONLY | O_NOFOLLOW`, verified via `fstat(S_ISREG)` and `os.pread(16, 0)` (`SQLite format 3\0`), and kept open while SQLite connects with lock-aware percent-encoded URI `?mode=ro` (no `immutable=1` on live databases, respecting SQLite locking and WAL/journal change detection under concurrent writers). Immediately after `connect()` (before any SQL runs) and again after the initial read lock opens sidecars, `/proc/self/fd` is checked to prove every file descriptor opened by SQLite matches the verified main DB or verified regular sidecar identity on the same filesystem. Connections enforce `PRAGMA query_only = ON`, `PRAGMA trusted_schema = OFF`, `PRAGMA busy_timeout = 400`, `SQLITE_LIMIT_LENGTH`, and an explicit `set_authorizer()` allowlist permitting only `SELECT`, `READ`, and read-only `PRAGMA`s. `Query X-Ray` runs only `EXPLAIN QUERY PLAN` on single `SELECT`/`WITH` statements and never mutates databases.
- **Strict deadlines & bounded value materialization:** Sample rows bound cell sizes inside SQL (`typeof` + `octet_length` + `substr` + `SQLITE_LIMIT_LENGTH`) and iterate the cursor under an explicit total byte cap so oversized `TEXT`/`BLOB` cells are never materialized into SQLite or Python memory. Every helper command enforces SQLite `set_progress_handler()` deadlines, bounded `stdin` reads, bounded non-symlink directory scans (`<= 1,400` dirs / `1.5s`), DDL caps, and kernel `SIGALRM` safety nets—paired with UI watchdogs, force-kill escalation, and queued restarts in `SchemaOverlay.qml`.
- **Zero network, zero daemons, zero temp files:** Never opens a network socket or writes to `/tmp`. Only a compact bar summary is written atomically via Quickshell `FileView` (`atomicWrites: true`) to `~/.local/state/omarchy-schema/state.json` inside a verified `0700` directory (`O_NOFOLLOW | O_DIRECTORY`).

## Uninstall

```bash
omarchy plugin remove newtorob.schema
```

## License

AGPL-3.0 — see [LICENSE](LICENSE).
