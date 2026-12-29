#!/usr/bin/env python3
"""Strictly read-only SQLite ER-graph, EXPLAIN QUERY PLAN, and B-Tree storage helper for Schema.

Security & reliability invariants:
- Python 3 standard library only (zero third-party packages).
- Zero network egress, zero temporary files, zero /tmp writes, zero privilege
  escalation, zero process signaling, zero database mutations.
- Every database file is verified with O_RDONLY | O_NOFOLLOW, fstat(S_ISREG),
  and the 16-byte "SQLite format 3\\x00" header before SQLite touches it.
- Triple read-only lock: SQLite URI ?mode=ro (percent-encoded path),
  PRAGMA query_only = ON, PRAGMA trusted_schema = OFF, and an explicit
  set_authorizer() allowlist permitting only SELECT/READ/read-only PRAGMAs.
- Strict wall-clock deadlines via sqlite3 progress_handler, bounded stdin
  reads, bounded directory traversal (followlinks=False), and SIGALRM safety nets.
- All paths and SQL queries pass strictly via stdin JSON (never argv).
"""

import json
import os
import re
import select
import signal
import sqlite3
import stat
import sys
import time
import urllib.parse

SQLITE_MAGIC = b"SQLite format 3\x00"
VALID_EXTS = (".sqlite3", ".sqlite", ".db", ".db3")

MAX_STDIN_BYTES = 65536
MAX_DISCOVER_DBS = 16
MAX_DISCOVER_DIRS = 1400
MAX_DISCOVER_DEPTH = 3
MAX_TABLES = 48
MAX_COLS_PER_TABLE = 64
MAX_FKS_PER_TABLE = 64
MAX_SAMPLE_ROWS = 20
MAX_CELL_CHARS = 120
MAX_DDL_CHARS = 4096
MAX_DBSTAT_FILE_BYTES = 64 * 1024 * 1024
MAX_SQL_CHARS = 4096

SKIP_DIR_NAMES = frozenset({
    ".git", ".hg", ".svn", "node_modules", ".venv", "venv", "__pycache__",
    "target", "dist", "build", ".cache", ".npm", ".cargo", ".rustup",
    ".local", ".mozilla", ".config", "vendor", "tmp", "log",
})

SCALAR_READONLY_PRAGMAS = frozenset({
    "page_size", "page_count", "freelist_count", "journal_mode",
    "foreign_keys", "synchronous", "cache_size", "schema_version",
})
TABLE_READONLY_PRAGMAS = frozenset({
    "table_info", "table_xinfo", "foreign_key_list", "index_list",
    "index_info", "index_xinfo",
})

SCAN_RE = re.compile(r"\bSCAN\s+(?:TABLE\s+)?(?:\"([^\"]+)\"|([A-Za-z_][A-Za-z0-9_$]*))", re.I)
SEARCH_RE = re.compile(r"\bSEARCH\s+(?:TABLE\s+)?(?:\"([^\"]+)\"|([A-Za-z_][A-Za-z0-9_$]*))", re.I)
FROM_JOIN_RE = re.compile(
    r"\b(?:FROM|JOIN)\s+(?:\"([^\"]+)\"|([A-Za-z_][A-Za-z0-9_$]*))"
    r"(?:\s+(?:AS\s+)?(?:\"([^\"]+)\"|([A-Za-z_][A-Za-z0-9_$]*)))?",
    re.I,
)
SQL_CLAUSE_WORDS = frozenset({
    "ON", "WHERE", "JOIN", "INNER", "LEFT", "RIGHT", "FULL", "OUTER", "CROSS",
    "GROUP", "ORDER", "LIMIT", "HAVING", "UNION", "EXCEPT", "INTERSECT", "SET",
})


def state_dir_path():
    home = os.environ.get("HOME") or os.path.expanduser("~")
    return os.path.join(home, ".local", "state", "omarchy-schema")


def ensure_private_state_dir():
    """Ensure ~/.local/state/omarchy-schema exists as a real 0700 user-owned directory."""
    sdir = state_dir_path()
    my_uid = os.getuid()
    os.makedirs(sdir, mode=0o700, exist_ok=True)
    flags = os.O_RDONLY | os.O_DIRECTORY | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(sdir, flags)
    try:
        st = os.fstat(fd)
        if not stat.S_ISDIR(st.st_mode):
            raise RuntimeError("Schema state directory is not a regular directory")
        if st.st_uid != my_uid:
            raise RuntimeError("Schema state directory is not owned by current user")
        if (stat.S_IMODE(st.st_mode) & 0o077) != 0:
            os.fchmod(fd, 0o700)
    finally:
        os.close(fd)
    return sdir


def arm_hard_deadline(seconds):
    def _on_alarm(_signum, _frame):
        try:
            os.write(1, b'{"ok":false,"timeout":true,"error":"Helper deadline exceeded"}\n')
        except OSError:
            pass
        os._exit(124)

    signal.signal(signal.SIGALRM, _on_alarm)
    signal.setitimer(signal.ITIMER_REAL, max(0.2, float(seconds)))


def disarm_hard_deadline():
    try:
        signal.setitimer(signal.ITIMER_REAL, 0.0)
    except Exception:
        pass


def read_stdin_bounded(max_bytes=MAX_STDIN_BYTES, timeout_sec=1.5):
    if sys.stdin.isatty():
        return ""
    try:
        fd = sys.stdin.fileno()
    except Exception:
        return ""
    chunks = []
    total = 0
    deadline = time.monotonic() + timeout_sec
    while total < max_bytes:
        rem = deadline - time.monotonic()
        if rem <= 0:
            break
        try:
            ready, _, _ = select.select([fd], [], [], rem)
        except Exception:
            break
        if not ready:
            break
        try:
            buf = os.read(fd, max_bytes - total)
        except OSError:
            break
        if not buf:
            break
        chunks.append(buf)
        total += len(buf)
    return b"".join(chunks).decode("utf-8", errors="replace")


def quote_ident(name):
    return '"' + str(name).replace('"', '""') + '"'


def resolve_user_path(raw_path):
    if not isinstance(raw_path, str):
        return None
    s = raw_path.strip()
    if not s or "\x00" in s or len(s) > 1024:
        return None
    if s.startswith("~/"):
        home = os.environ.get("HOME") or os.path.expanduser("~")
        s = os.path.join(home, s[2:])
    if not os.path.isabs(s):
        return None
    return os.path.normpath(s)


def verify_sqlite_regular_file(path):
    """Verify path is a readable non-symlink regular file starting with SQLite 3 magic."""
    norm = resolve_user_path(path)
    if not norm:
        return None, "Path must be an absolute path"
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    fd = None
    try:
        fd = os.open(norm, flags)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return None, "Target is not a regular file"
        if st.st_size < 100:
            return None, "File is too small to be a SQLite database"
        hdr = os.read(fd, 16)
        if hdr != SQLITE_MAGIC:
            return None, "File is not a SQLite 3 database"
        return {"path": norm, "sizeBytes": st.st_size, "mtime": int(st.st_mtime)}, ""
    except OSError as exc:
        return None, str(exc)[:160]
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass


def strict_readonly_authorizer(action, arg1, arg2, dbname, source):
    """SQLite authorizer allowing strictly read-only inspection and EXPLAIN."""
    if action == sqlite3.SQLITE_SELECT:
        return sqlite3.SQLITE_OK
    if action == sqlite3.SQLITE_READ:
        return sqlite3.SQLITE_OK
    if action == sqlite3.SQLITE_FUNCTION:
        if arg2 and str(arg2).lower() == "load_extension":
            return sqlite3.SQLITE_DENY
        return sqlite3.SQLITE_OK
    if action == sqlite3.SQLITE_PRAGMA:
        pname = str(arg1 or "").lower()
        if pname in TABLE_READONLY_PRAGMAS:
            return sqlite3.SQLITE_OK
        if pname in SCALAR_READONLY_PRAGMAS and arg2 is None:
            return sqlite3.SQLITE_OK
        return sqlite3.SQLITE_DENY
    return sqlite3.SQLITE_DENY


def open_readonly_sqlite(path, deadline):
    """Open verified SQLite DB with triple read-only protection and a VM progress deadline."""
    meta, err = verify_sqlite_regular_file(path)
    if meta is None:
        raise ValueError(err or "Invalid SQLite file")

    encoded = urllib.parse.quote(meta["path"], safe="/")
    conn = None
    last_exc = None
    for uri in (f"file:{encoded}?mode=ro", f"file:{encoded}?mode=ro&immutable=1"):
        try:
            conn = sqlite3.connect(uri, uri=True, timeout=0.6, check_same_thread=True)
            # Lock down schema & writes BEFORE enabling authorizer
            conn.execute("PRAGMA query_only = ON")
            conn.execute("PRAGMA trusted_schema = OFF")
            conn.execute("PRAGMA busy_timeout = 400")
            # Quick smoke read to confirm snapshot works cleanly
            conn.execute("SELECT 1 FROM sqlite_master LIMIT 1").fetchall()
            break
        except Exception as exc:
            last_exc = exc
            if conn is not None:
                try:
                    conn.close()
                except Exception:
                    pass
                conn = None
    if conn is None:
        raise RuntimeError(f"Could not open read-only SQLite database: {last_exc}")

    def _progress():
        return 1 if time.monotonic() >= deadline else 0

    conn.set_progress_handler(_progress, 1000)
    conn.set_authorizer(strict_readonly_authorizer)
    return conn, meta


def display_short_path(path):
    home = os.environ.get("HOME") or os.path.expanduser("~")
    if path.startswith(home + "/"):
        return "~/" + path[len(home) + 1:]
    return path


def discover_command(req):
    arm_hard_deadline(3.5)
    try:
        try:
            ensure_private_state_dir()
        except Exception:
            pass

        home = os.environ.get("HOME") or os.path.expanduser("~")
        roots = []
        seen_roots = set()

        def add_root(p):
            rp = resolve_user_path(p)
            if rp and rp not in seen_roots and os.path.isdir(rp) and not os.path.islink(rp):
                seen_roots.add(rp)
                roots.append(rp)

        pinned_raw = str(req.get("dbPath") or "").strip()
        extra_root = str(req.get("searchRoot") or "").strip()

        found = []
        seen_files = set()
        pinned_error = ""

        if pinned_raw:
            meta, err = verify_sqlite_regular_file(pinned_raw)
            if meta is not None:
                seen_files.add(meta["path"])
                found.append({
                    "name": os.path.basename(meta["path"]),
                    "path": meta["path"],
                    "shortPath": display_short_path(meta["path"]),
                    "sizeMb": round(meta["sizeBytes"] / (1024.0 * 1024.0), 2),
                    "mtime": meta["mtime"],
                    "pinned": True,
                })
            else:
                pinned_error = f"Configured dbPath rejected: {err}"

        if extra_root:
            add_root(extra_root)

        for sub in ("projects", "Projects", "code", "Code", "dev", "work", "src", "rails"):
            add_root(os.path.join(home, sub))

        deadline = time.monotonic() + 1.5
        dirs_visited = 0

        for root_dir in roots:
            if time.monotonic() >= deadline or len(found) >= MAX_DISCOVER_DBS or dirs_visited >= MAX_DISCOVER_DIRS:
                break
            stack = [(root_dir, 0)]
            while stack:
                if time.monotonic() >= deadline or len(found) >= MAX_DISCOVER_DBS or dirs_visited >= MAX_DISCOVER_DIRS:
                    break
                cur, depth = stack.pop()
                dirs_visited += 1
                try:
                    entries = list(os.scandir(cur))
                except OSError:
                    continue
                for ent in entries:
                    if time.monotonic() >= deadline or len(found) >= MAX_DISCOVER_DBS:
                        break
                    try:
                        if ent.is_symlink():
                            continue
                        if ent.is_dir(follow_symlinks=False):
                            if depth < MAX_DISCOVER_DEPTH and ent.name not in SKIP_DIR_NAMES and not ent.name.startswith("."):
                                stack.append((ent.path, depth + 1))
                        elif ent.is_file(follow_symlinks=False):
                            low = ent.name.lower()
                            if low.endswith(VALID_EXTS) and not low.endswith(("-wal", "-shm", "-journal")):
                                norm = os.path.normpath(ent.path)
                                if norm in seen_files:
                                    continue
                                meta, _ = verify_sqlite_regular_file(norm)
                                if meta is not None:
                                    seen_files.add(norm)
                                    found.append({
                                        "name": ent.name,
                                        "path": norm,
                                        "shortPath": display_short_path(norm),
                                        "sizeMb": round(meta["sizeBytes"] / (1024.0 * 1024.0), 2),
                                        "mtime": meta["mtime"],
                                        "pinned": False,
                                    })
                    except OSError:
                        continue

        # Sort pinned first, then most recently modified
        found.sort(key=lambda d: (0 if d["pinned"] else 1, -d["mtime"]))
        emit({"ok": True, "databases": found[:MAX_DISCOVER_DBS], "pinnedError": pinned_error})
    finally:
        disarm_hard_deadline()


def compute_er_layout(tables):
    """Layered topological layout placing referenced parents left and child tables right."""
    by_id = {t["id"]: t for t in tables}
    parents = {t["id"]: set() for t in tables}
    children = {t["id"]: set() for t in tables}

    for t in tables:
        for col in t["cols"]:
            fk = col.get("fk")
            if fk and "." in fk:
                dst = fk.split(".", 1)[0]
                if dst in by_id and dst != t["id"]:
                    parents[t["id"]].add(dst)
                    children[dst].add(t["id"])

    # Assign column layers via bounded relaxation (handles cycles safely)
    layer = {t["id"]: 0 for t in tables}
    for _ in range(min(8, len(tables))):
        changed = False
        for t in tables:
            tid = t["id"]
            if parents[tid]:
                target = min(4, max(layer[p] for p in parents[tid]) + 1)
                if target > layer[tid]:
                    layer[tid] = target
                    changed = True
        if not changed:
            break

    buckets = {}
    for t in tables:
        l = layer[t["id"]]
        buckets.setdefault(l, []).append(t)

    # Sort each layer by connectivity (most referenced / largest first)
    for l in buckets:
        buckets[l].sort(key=lambda t: (-len(children[t["id"]]), -t["rows"], t["id"]))

    col_x = 54
    for l in sorted(buckets.keys()):
        cur_y = 74
        for t in buckets[l]:
            t["x"] = col_x
            t["y"] = cur_y
            card_h = 36 + min(10, len(t["cols"])) * 24 + 14
            cur_y += card_h + 36
        col_x += 340


def build_default_queries(tables):
    """Generate immediately runnable read-only EXPLAIN presets tailored to this database."""
    presets = []
    by_id = {t["id"]: t for t in tables}

    # 1. Highlight an unindexed foreign key JOIN if one exists!
    for t in tables:
        for col in t["cols"]:
            if col.get("fk") and not col.get("indexed"):
                dst_tbl, dst_col = col["fk"].split(".", 1)
                if dst_tbl in by_id:
                    presets.append({
                        "key": "unindexed_fk",
                        "label": f"Unindexed FK ({t['id']}.{col['name']})",
                        "sql": (
                            f"SELECT p.*, c.*\n"
                            f"FROM {quote_ident(dst_tbl)} p\n"
                            f"JOIN {quote_ident(t['id'])} c ON c.{quote_ident(col['name'])} = p.{quote_ident(dst_col)}\n"
                            f"LIMIT 25;"
                        ),
                    })
                    break
        if presets:
            break

    # 2. Any valid FK JOIN in the database
    for t in tables:
        for col in t["cols"]:
            if col.get("fk") and col.get("indexed"):
                dst_tbl, dst_col = col["fk"].split(".", 1)
                if dst_tbl in by_id:
                    presets.append({
                        "key": "indexed_join",
                        "label": f"Indexed JOIN ({dst_tbl} -> {t['id']})",
                        "sql": (
                            f"SELECT p.*, c.*\n"
                            f"FROM {quote_ident(dst_tbl)} p\n"
                            f"JOIN {quote_ident(t['id'])} c ON c.{quote_ident(col['name'])} = p.{quote_ident(dst_col)}\n"
                            f"LIMIT 25;"
                        ),
                    })
                    break
        if len(presets) >= 2:
            break

    # 3. Fallback single-table query on the largest table
    if tables:
        biggest = max(tables, key=lambda x: x["rows"])
        pk_col = next((c["name"] for c in biggest["cols"] if c.get("pk")), biggest["cols"][0]["name"] if biggest["cols"] else "rowid")
        presets.append({
            "key": "pk_lookup",
            "label": f"PK Lookup ({biggest['id']})",
            "sql": f"SELECT * FROM {quote_ident(biggest['id'])} WHERE {quote_ident(pk_col)} = 1 LIMIT 10;",
        })

    return presets[:3]


def inspect_command(req):
    arm_hard_deadline(4.5)
    conn = None
    try:
        path = str(req.get("path") or "").strip()
        deadline = time.monotonic() + 3.5
        conn, meta = open_readonly_sqlite(path, deadline)

        def scalar_pragma(name, default=None):
            try:
                row = conn.execute(f"PRAGMA {name}").fetchone()
                return row[0] if row else default
            except Exception:
                return default

        page_size = int(scalar_pragma("page_size", 4096) or 4096)
        page_count = int(scalar_pragma("page_count", 0) or 0)
        freelist_count = int(scalar_pragma("freelist_count", 0) or 0)
        journal_mode = str(scalar_pragma("journal_mode", "delete") or "delete").upper()
        fk_enforced = bool(int(scalar_pragma("foreign_keys", 0) or 0))
        sync_code = int(scalar_pragma("synchronous", 2) or 2)
        sync_names = {0: "OFF", 1: "NORMAL", 2: "FULL", 3: "EXTRA"}
        synchronous = sync_names.get(sync_code, str(sync_code))

        # Check WAL file size read-only (non-symlink)
        wal_bytes = 0
        try:
            wst = os.lstat(meta["path"] + "-wal")
            if stat.S_ISREG(wst.st_mode):
                wal_bytes = wst.st_size
        except OSError:
            pass

        # Read user tables from sqlite_master
        master_rows = conn.execute(
            "SELECT name, sql FROM sqlite_master "
            "WHERE type = 'table' AND name NOT LIKE 'sqlite_%' "
            "ORDER BY name LIMIT ?",
            (MAX_TABLES,),
        ).fetchall()

        # Byte-exact table + index sizes via dbstat when compiled in (bounded <= 64MB & 0.6s)
        dbstat_sizes = {}
        if meta["sizeBytes"] <= MAX_DBSTAT_FILE_BYTES:
            dbstat_deadline = min(deadline, time.monotonic() + 0.6)
            conn.set_progress_handler(lambda: 1 if time.monotonic() >= dbstat_deadline else 0, 2000)
            try:
                for obj_name, total_bytes in conn.execute(
                    "SELECT name, SUM(pgsize) FROM dbstat GROUP BY name"
                ).fetchall():
                    dbstat_sizes[obj_name] = int(total_bytes or 0)
            except Exception:
                dbstat_sizes = {}
            finally:
                conn.set_progress_handler(lambda: 1 if time.monotonic() >= deadline else 0, 1000)

        # Optional sqlite_stat1 row estimates for instant fallback on huge tables
        stat1_rows = {}
        try:
            for tbl, stat_txt in conn.execute("SELECT tbl, stat FROM sqlite_stat1").fetchall():
                first = str(stat_txt or "").split()[0] if stat_txt else ""
                if first.isdigit():
                    stat1_rows[tbl] = int(first)
        except Exception:
            pass

        tables = []
        total_indexes = 0
        missing_fk_count = 0

        for tbl_name, tbl_ddl in master_rows:
            if time.monotonic() >= deadline:
                break
            qt = quote_ident(tbl_name)

            # Columns
            col_rows = conn.execute(f"PRAGMA table_info({qt})").fetchall()
            # Foreign keys
            fk_rows = conn.execute(f"PRAGMA foreign_key_list({qt})").fetchall()
            fk_map = {}
            for fk in fk_rows[:MAX_FKS_PER_TABLE]:
                # (id, seq, table, from, to, on_update, on_delete, match)
                src_col = str(fk[3] or "")
                dst_tbl = str(fk[2] or "")
                dst_col = str(fk[4] or "id")
                if src_col and dst_tbl:
                    fk_map[src_col] = f"{dst_tbl}.{dst_col}"

            # Indexes + leading indexed columns (a FK is covered if an index leads with that column!)
            idx_rows = conn.execute(f"PRAGMA index_list({qt})").fetchall()
            leading_indexed_cols = set()
            unique_cols = set()
            idx_ddls = []
            idx_bytes_sum = 0
            tbl_idx_count = 0
            for idx in idx_rows:
                # (seq, name, unique, origin, partial)
                iname = str(idx[1] or "")
                is_unique = bool(idx[2])
                tbl_idx_count += 1
                idx_bytes_sum += dbstat_sizes.get(iname, 0)
                info_rows = conn.execute(f"PRAGMA index_info({quote_ident(iname)})").fetchall()
                if info_rows:
                    first_col = str(info_rows[0][2] or "")
                    if first_col:
                        leading_indexed_cols.add(first_col)
                    if is_unique and len(info_rows) == 1 and first_col:
                        unique_cols.add(first_col)
                try:
                    r_sql = conn.execute(
                        "SELECT sql FROM sqlite_master WHERE type='index' AND name=?", (iname,)
                    ).fetchone()
                    if r_sql and r_sql[0]:
                        idx_ddls.append(str(r_sql[0]) + ";")
                except Exception:
                    pass

            total_indexes += tbl_idx_count

            cols = []
            pk_cols = [str(c[1]) for c in col_rows if c[5]]
            for c in col_rows[:MAX_COLS_PER_TABLE]:
                # (cid, name, type, notnull, dflt_value, pk)
                cname = str(c[1] or "")
                ctype = str(c[2] or "ANY").upper()
                is_pk = bool(c[5])
                fk_target = fk_map.get(cname, "")
                # PK column is indexed if it's the sole PK or the first column of a composite PK
                pk_indexed = is_pk and (len(pk_cols) == 1 or c[5] == 1)
                is_indexed = pk_indexed or (cname in leading_indexed_cols)
                if fk_target and not is_indexed:
                    missing_fk_count += 1
                cols.append({
                    "name": cname,
                    "type": ctype[:24],
                    "pk": is_pk,
                    "unique": cname in unique_cols,
                    "notnull": bool(c[3]),
                    "fk": fk_target,
                    "indexed": is_indexed,
                })

            # Row count (fast bounded COUNT(*) with sqlite_stat1 fallback if huge)
            row_count = 0
            row_estimated = False
            if tbl_name in stat1_rows and meta["sizeBytes"] > 32 * 1024 * 1024:
                row_count = stat1_rows[tbl_name]
                row_estimated = True
            else:
                count_deadline = min(deadline, time.monotonic() + 0.25)
                conn.set_progress_handler(lambda: 1 if time.monotonic() >= count_deadline else 0, 2000)
                try:
                    rc = conn.execute(f"SELECT COUNT(*) FROM {qt}").fetchone()
                    row_count = int(rc[0] or 0) if rc else 0
                except sqlite3.OperationalError:
                    row_count = stat1_rows.get(tbl_name, 0)
                    row_estimated = True
                finally:
                    conn.set_progress_handler(lambda: 1 if time.monotonic() >= deadline else 0, 1000)

            data_bytes = dbstat_sizes.get(tbl_name, 0)
            full_ddl = (str(tbl_ddl or "") + ";")
            if idx_ddls:
                full_ddl += "\n" + "\n".join(idx_ddls)

            tables.append({
                "id": tbl_name,
                "rows": row_count,
                "rowsEstimated": row_estimated,
                "dataMb": round(data_bytes / (1024.0 * 1024.0), 3),
                "idxMb": round(idx_bytes_sum / (1024.0 * 1024.0), 3),
                "indexCount": tbl_idx_count,
                "cols": cols,
                "ddl": full_ddl[:MAX_DDL_CHARS],
            })

        # Fallback byte weighting if dbstat wasn't available
        if tables and all(t["dataMb"] == 0 for t in tables) and meta["sizeBytes"] > 0:
            tot_r = sum(max(1, t["rows"]) for t in tables)
            usable_mb = max(0.01, (meta["sizeBytes"] - freelist_count * page_size) / (1024.0 * 1024.0))
            for t in tables:
                t["dataMb"] = round(usable_mb * (max(1, t["rows"]) / float(tot_r)), 3)

        compute_er_layout(tables)
        queries = build_default_queries(tables)

        emit({
            "ok": True,
            "db": {
                "name": os.path.basename(meta["path"]),
                "path": meta["path"],
                "shortPath": display_short_path(meta["path"]),
                "sizeMb": round(meta["sizeBytes"] / (1024.0 * 1024.0), 2),
                "walMb": round(wal_bytes / (1024.0 * 1024.0), 2),
                "freeMb": round((freelist_count * page_size) / (1024.0 * 1024.0), 2),
                "pageSize": page_size,
                "pageCount": page_count,
                "freelistCount": freelist_count,
                "journal": journal_mode,
                "foreignKeys": fk_enforced,
                "synchronous": synchronous,
                "totalIndexes": total_indexes,
                "missingFkCount": missing_fk_count,
                "hasDbstat": bool(dbstat_sizes),
                "tables": tables,
                "queries": queries,
            },
        })
    except Exception as exc:
        emit({"ok": False, "error": str(exc)[:220]})
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass
        disarm_hard_deadline()


def rows_command(req):
    arm_hard_deadline(2.5)
    conn = None
    try:
        path = str(req.get("path") or "").strip()
        table = str(req.get("table") or "").strip()
        deadline = time.monotonic() + 1.8
        conn, _ = open_readonly_sqlite(path, deadline)

        exists = conn.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name=?", (table,)
        ).fetchone()
        if not exists:
            emit({"ok": False, "error": "Table not found"})
            return

        cur = conn.execute(f"SELECT * FROM {quote_ident(table)} LIMIT ?", (MAX_SAMPLE_ROWS,))
        col_names = [str(d[0])[:48] for d in (cur.description or [])][:MAX_COLS_PER_TABLE]
        out_rows = []
        for r in cur.fetchall():
            rec = {}
            for i, cname in enumerate(col_names):
                v = r[i] if i < len(r) else None
                if v is None:
                    rec[cname] = None
                elif isinstance(v, (bytes, bytearray)):
                    rec[cname] = f"<BLOB {len(v)}B>"
                else:
                    s = str(v)
                    rec[cname] = s[:MAX_CELL_CHARS] + ("…" if len(s) > MAX_CELL_CHARS else "")
            out_rows.append(rec)

        emit({"ok": True, "table": table, "columns": col_names, "rows": out_rows})
    except Exception as exc:
        emit({"ok": False, "error": str(exc)[:200]})
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass
        disarm_hard_deadline()


def sanitize_select_sql(raw_sql):
    """Validate that raw_sql is a single read-only SELECT/WITH statement for EXPLAIN QUERY PLAN."""
    s = str(raw_sql or "").strip()
    if not s or len(s) > MAX_SQL_CHARS:
        return None, "SQL query must be 1–4096 characters"
    # Strip trailing semicolons only; reject multi-statement queries
    while s.endswith(";"):
        s = s[:-1].strip()
    if ";" in s:
        return None, "Only a single SELECT/WITH query is allowed"
    # Strip leading SQL comments for keyword check
    probe = re.sub(r"^(?:\s*--[^\n]*\n|\s*/\*.*?\*/)*\s*", "", s, flags=re.S)
    first_word = probe.split(None, 1)[0].upper() if probe else ""
    if first_word not in ("SELECT", "WITH"):
        return None, "Only read-only SELECT or WITH queries are allowed"
    return s, ""


def explain_command(req):
    arm_hard_deadline(2.5)
    conn = None
    try:
        path = str(req.get("path") or "").strip()
        sql, err = sanitize_select_sql(req.get("sql"))
        if sql is None:
            emit({"ok": False, "error": err})
            return

        deadline = time.monotonic() + 1.8
        conn, _ = open_readonly_sqlite(path, deadline)

        real_tables = {
            str(r[0]): str(r[0])
            for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'").fetchall()
        }
        real_lower = {k.lower(): k for k in real_tables}
        alias_map = dict(real_lower)
        for m in FROM_JOIN_RE.finditer(sql):
            tname = m.group(1) or m.group(2) or ""
            aname = m.group(3) or m.group(4) or ""
            canon = real_lower.get(tname.lower())
            if canon and aname and aname.upper() not in SQL_CLAUSE_WORDS:
                alias_map[aname.lower()] = canon

        def resolve_tbl(raw_name):
            if not raw_name:
                return ""
            return alias_map.get(raw_name.lower(), raw_name)

        plan_rows = conn.execute(f"EXPLAIN QUERY PLAN {sql}").fetchall()
        steps = []
        scanned_tables = []
        touched_tables = []

        for r in plan_rows[:64]:
            detail = str(r[3] if len(r) >= 4 else r[-1])
            low = detail.lower()
            risk = "ok"
            tbl_hit = ""
            m_scan = SCAN_RE.search(detail)
            m_search = SEARCH_RE.search(detail)
            if m_scan and "subquery" not in low and "constant" not in low:
                raw_hit = m_scan.group(1) or m_scan.group(2) or ""
                tbl_hit = resolve_tbl(raw_hit)
                if "covering index" in low:
                    risk = "ok"
                else:
                    risk = "high"
                    if tbl_hit and tbl_hit not in scanned_tables:
                        scanned_tables.append(tbl_hit)
                if tbl_hit and tbl_hit not in touched_tables:
                    touched_tables.append(tbl_hit)
            elif m_search:
                raw_hit = m_search.group(1) or m_search.group(2) or ""
                tbl_hit = resolve_tbl(raw_hit)
                if tbl_hit and tbl_hit not in touched_tables:
                    touched_tables.append(tbl_hit)
            elif "temp b-tree" in low:
                risk = "med"

            steps.append({
                "id": int(r[0]) if len(r) >= 1 and isinstance(r[0], int) else len(steps),
                "parent": int(r[1]) if len(r) >= 2 and isinstance(r[1], int) else 0,
                "detail": detail[:240],
                "risk": risk,
                "table": tbl_hit,
            })

        # Suggest CREATE INDEX if a scanned table has an unindexed FK referenced in the query
        suggestions = []
        for tbl in scanned_tables[:4]:
            exists = conn.execute(
                "SELECT name FROM sqlite_master WHERE type='table' AND name=?", (tbl,)
            ).fetchone()
            if not exists:
                continue
            qt = quote_ident(tbl)
            fks = conn.execute(f"PRAGMA foreign_key_list({qt})").fetchall()
            idxs = conn.execute(f"PRAGMA index_list({qt})").fetchall()
            leading = set()
            for ix in idxs:
                inf = conn.execute(f"PRAGMA index_info({quote_ident(ix[1])})").fetchall()
                if inf and inf[0][2]:
                    leading.add(str(inf[0][2]))
            for fk in fks:
                col = str(fk[3] or "")
                if col and col not in leading and col.lower() in sql.lower():
                    suggestions.append(
                        f"CREATE INDEX idx_{tbl}_{col} ON {quote_ident(tbl)}({quote_ident(col)});"
                    )

        emit({
            "ok": True,
            "sql": sql,
            "steps": steps,
            "touchedTables": touched_tables,
            "scannedTables": scanned_tables,
            "suggestions": suggestions[:4],
        })
    except Exception as exc:
        emit({"ok": False, "error": str(exc)[:220]})
    finally:
        if conn is not None:
            try:
                conn.close()
            except Exception:
                pass
        disarm_hard_deadline()


def emit(obj):
    sys.stdout.write(json.dumps(obj, separators=(",", ":")))
    sys.stdout.flush()


def main():
    if len(sys.argv) < 2:
        sys.exit(2)
    cmd = sys.argv[1]
    arm_hard_deadline(5.0)
    try:
        raw_in = read_stdin_bounded(MAX_STDIN_BYTES, timeout_sec=1.5).strip()
        req = {}
        if raw_in:
            try:
                parsed = json.loads(raw_in)
                if isinstance(parsed, dict):
                    req = parsed
            except ValueError:
                pass

        if cmd == "discover":
            discover_command(req)
        elif cmd == "inspect":
            inspect_command(req)
        elif cmd == "rows":
            rows_command(req)
        elif cmd == "explain":
            explain_command(req)
        else:
            sys.exit(2)
    finally:
        disarm_hard_deadline()


if __name__ == "__main__":
    main()
