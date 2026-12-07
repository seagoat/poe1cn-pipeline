#!/usr/bin/env python
"""PoE1 CN data warehouse: JSONL -> SQLite importer (Python 3.8+, stdlib only).

Owner: warehouse-dev. ASCII only source.

Usage:
    python warehouse_db.py --root <pipeline root> [--json] [--rebuild]

Reads (when present):
    <root>/data/warehouse/{snapshots,characters,items,events}.jsonl
Writes:
    <root>/data/warehouse/poe1cn.db
    <root>/data/warehouse/poe1cn.db.state.json

Incremental import: the state file stores, per JSONL table, the byte offset and
line count already imported. On every run only complete lines after the stored
offset are read and inserted. Snapshot rows are additionally guarded by a
"snapshotId already present in this table" check, so a lost state file (or a
crash between commit and state write) never duplicates rows.

Schema version 2 adds item grid placement (x, y, w, h INTEGER) to the items
table. Existing schema 1 databases are upgraded in place with
"ALTER TABLE items ADD COLUMN ...", so previously imported rows keep NULL
coordinates until the JSONL rows are regenerated and the DB is rebuilt
("--rebuild").

Prints one JSON object on stdout:
    {"ok": true, "db": "<abs path>", "rows": {...}, "imported": {...}, "ms": 123}
Errors are reported as {"ok": false, "error": "..."} with exit code 1.
"""

import argparse
import json
import os
import sqlite3
import sys
import time

SCHEMA_VERSION = 5
BATCH_SIZE = 1000

# Table column order strictly follows CONTRACT.md section 17.
TABLES = {
    "snapshots": [
        ("snapshotId", "TEXT"),
        ("time", "TEXT"),
        ("ok", "INTEGER"),
        ("characterName", "TEXT"),
        ("level", "INTEGER"),
        ("league", "TEXT"),
        ("equipment", "INTEGER"),
        ("inventory", "INTEGER"),
        ("treeJewels", "INTEGER"),
        ("stashTabs", "INTEGER"),
        ("stashItems", "INTEGER"),
        ("passiveNodes", "INTEGER"),
        ("gold", "INTEGER"),
    ],
    "characters": [
        ("snapshotId", "TEXT"),
        ("time", "TEXT"),
        ("characterName", "TEXT"),
        ("level", "INTEGER"),
        ("className", "TEXT"),
        ("league", "TEXT"),
        ("gold", "INTEGER"),
        ("equipmentKeysJson", "TEXT"),
    ],
    "items": [
        ("snapshotId", "TEXT"),
        ("time", "TEXT"),
        ("itemKey", "TEXT"),
        ("locationKind", "TEXT"),
        ("slot", "TEXT"),
        ("inventoryId", "TEXT"),
        ("tabIndex", "INTEGER"),
        ("tabName", "TEXT"),
        ("rarity", "TEXT"),
        ("typeLine", "TEXT"),
        ("name", "TEXT"),
        ("ilvl", "INTEGER"),
        ("corrupted", "INTEGER"),
        ("links", "INTEGER"),
        ("stackSize", "INTEGER"),
        ("modsTextJson", "TEXT"),
        # Grid placement (schema 2). Appended after modsTextJson on purpose: an
        # older schema 1 database is upgraded with ALTER TABLE ADD COLUMN, which
        # appends the same order, so migrated and freshly created DBs match.
        ("x", "INTEGER"),
        ("y", "INTEGER"),
        ("w", "INTEGER"),
        ("h", "INTEGER"),
    ],
    "events": [
        ("snapshotId", "TEXT"),
        ("time", "TEXT"),
        ("event", "TEXT"),
        ("itemKey", "TEXT"),
        ("typeLine", "TEXT"),
        ("rarity", "TEXT"),
        ("ilvl", "INTEGER"),
        ("fromJson", "TEXT"),
        ("toJson", "TEXT"),
        ("delta", "INTEGER"),
    ],
    # Reserved for future valuation / price tracking, no JSONL source yet.
    "prices": [
        ("time", "TEXT"),
        ("league", "TEXT"),
        ("itemKey", "TEXT"),
        ("typeLine", "TEXT"),
        ("source", "TEXT"),
        ("amount", "REAL"),
        ("currency", "TEXT"),
    ],
    # Character dimension history (schema 3). Written by the MCP history ingest
    # (poe-character-mcp history_ingest), not by the pipeline: the cloud payload
    # has no flat table for socketed gems or allocated passive nodes.
    "skills": [
        ("snapshotId", "TEXT"),
        ("time", "TEXT"),
        ("characterName", "TEXT"),
        ("slot", "TEXT"),
        ("gemName", "TEXT"),
        ("typeLine", "TEXT"),
        ("isSupport", "INTEGER"),
        ("level", "INTEGER"),
        ("quality", "INTEGER"),
        ("corrupted", "INTEGER"),
    ],
    "passives": [
        ("snapshotId", "TEXT"),
        ("time", "TEXT"),
        ("characterName", "TEXT"),
        ("nodeId", "INTEGER"),
        ("name", "TEXT"),
        ("kind", "TEXT"),
        ("masteryEffect", "INTEGER"),
    ],
    # Per-snapshot currency holdings (schema 4). One row per currency type and
    # binding state, so a wealth curve is a plain GROUP BY. Written by the MCP
    # history ingest from the raw stash (the CN `lockedToAccount` flag lives only
    # there and is what separates tradable from account-bound orbs).
    "wealth": [
        ("snapshotId", "TEXT"),
        ("time", "TEXT"),
        ("characterName", "TEXT"),
        ("typeLine", "TEXT"),
        ("quantity", "INTEGER"),
        ("bound", "INTEGER"),
    ],
    # PoB calculation samples (schema 5). Written opportunistically whenever a host
    # computes a build (copilot sync_pob_calc / backfill), so a history curve can
    # read the numbers without recomputing. xmlHash lets a stale sample be spotted.
    "metrics": [
        ("snapshotId", "TEXT"),
        ("time", "TEXT"),
        ("characterName", "TEXT"),
        ("source", "TEXT"),
        ("pobVersion", "TEXT"),
        ("dps", "REAL"),
        ("dpsSource", "TEXT"),
        ("ehp", "REAL"),
        ("life", "REAL"),
        ("energyShield", "REAL"),
        ("physMaxHit", "REAL"),
        ("fireRes", "INTEGER"),
        ("coldRes", "INTEGER"),
        ("lightRes", "INTEGER"),
        ("chaosRes", "INTEGER"),
        ("xmlHash", "TEXT"),
        ("recordedAt", "TEXT"),
    ],
}
JSONL_TABLES = ("snapshots", "characters", "items", "events", "skills", "passives", "wealth", "metrics")

INDEXES = (
    ("idx_snapshots_snapshotId", "snapshots", "snapshotId"),
    ("idx_snapshots_time", "snapshots", "time"),
    ("idx_characters_snapshotId", "characters", "snapshotId"),
    ("idx_items_snapshotId", "items", "snapshotId"),
    ("idx_items_itemKey", "items", "itemKey"),
    ("idx_items_typeLine", "items", "typeLine"),
    ("idx_items_time", "items", "time"),
    ("idx_events_snapshotId", "events", "snapshotId"),
    ("idx_events_itemKey", "events", "itemKey"),
    ("idx_events_time", "events", "time"),
    ("idx_prices_time", "prices", "time"),
    ("idx_prices_itemKey", "prices", "itemKey"),
    ("idx_skills_snapshotId", "skills", "snapshotId"),
    ("idx_skills_gemName", "skills", "gemName"),
    ("idx_passives_snapshotId", "passives", "snapshotId"),
    ("idx_passives_nodeId", "passives", "nodeId"),
    ("idx_wealth_snapshotId", "wealth", "snapshotId"),
    ("idx_wealth_typeLine", "wealth", "typeLine"),
    ("idx_metrics_snapshotId", "metrics", "snapshotId"),
    ("idx_metrics_characterName", "metrics", "characterName"),
    ("idx_snapshots_characterName", "snapshots", "characterName"),
)


def quote_ident(name):
    return '"' + name.replace('"', '""') + '"'


def resolve_paths(root, db_path=None, state_path=None):
    warehouse_dir = os.path.join(os.path.abspath(root), "data", "warehouse")
    db = db_path or os.path.join(warehouse_dir, "poe1cn.db")
    state = state_path or os.path.join(warehouse_dir, "poe1cn.db.state.json")
    return warehouse_dir, os.path.abspath(db), os.path.abspath(state)


def ensure_schema(conn):
    for table, columns in TABLES.items():
        column_sql = ", ".join(
            quote_ident(name) + " " + col_type for name, col_type in columns
        )
        conn.execute(
            "CREATE TABLE IF NOT EXISTS " + quote_ident(table) + " (" + column_sql + ")"
        )
        # Forward compatible schema upgrade: add columns missing from an older DB.
        existing = set()
        for row in conn.execute("PRAGMA table_info(" + quote_ident(table) + ")"):
            existing.add(row[1])
        for name, col_type in columns:
            if name not in existing:
                conn.execute(
                    "ALTER TABLE "
                    + quote_ident(table)
                    + " ADD COLUMN "
                    + quote_ident(name)
                    + " "
                    + col_type
                )
    for index_name, table, column in INDEXES:
        conn.execute(
            "CREATE INDEX IF NOT EXISTS "
            + quote_ident(index_name)
            + " ON "
            + quote_ident(table)
            + " ("
            + quote_ident(column)
            + ")"
        )
    conn.execute("PRAGMA user_version = " + str(SCHEMA_VERSION))


def load_state(state_path):
    if not os.path.isfile(state_path):
        return {"schema": SCHEMA_VERSION, "tables": {}}
    try:
        with open(state_path, "r", encoding="utf-8-sig") as handle:
            state = json.load(handle)
    except (OSError, ValueError):
        return {"schema": SCHEMA_VERSION, "tables": {}}
    if not isinstance(state, dict):
        return {"schema": SCHEMA_VERSION, "tables": {}}
    tables = state.get("tables")
    if not isinstance(tables, dict):
        state["tables"] = {}
    return state


def save_state(state_path, state):
    state["schema"] = SCHEMA_VERSION
    state["updatedAt"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    parent = os.path.dirname(state_path)
    if parent and not os.path.isdir(parent):
        os.makedirs(parent)
    tmp_path = state_path + ".tmp"
    with open(tmp_path, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(state, handle, ensure_ascii=False, sort_keys=True)
        handle.write("\n")
    os.replace(tmp_path, state_path)


def read_new_lines(path, offset):
    """Return (lines, new_offset). Only newline-terminated complete lines are used."""
    if not os.path.isfile(path):
        return [], 0
    size = os.path.getsize(path)
    if offset < 0 or offset > size:
        offset = 0
    with open(path, "rb") as handle:
        handle.seek(offset)
        chunk = handle.read()
    cut = chunk.rfind(b"\n")
    if cut < 0:
        return [], offset
    payload = chunk[: cut + 1]
    text = payload.decode("utf-8-sig" if offset == 0 else "utf-8", errors="strict")
    lines = [line for line in text.split("\n") if line.strip()]
    return lines, offset + len(payload)


def json_value(value):
    if value is None:
        return None
    if isinstance(value, bool):
        return 1 if value else 0
    if isinstance(value, (dict, list)):
        return json.dumps(value, ensure_ascii=False, separators=(",", ":"))
    return value


def parse_rows(table, lines):
    rows = []
    columns = [name for name, _ in TABLES[table]]
    for line_number, line in enumerate(lines, 1):
        try:
            record = json.loads(line)
        except ValueError as exc:
            raise ValueError(
                "invalid JSON in " + table + ".jsonl at new line " + str(line_number) + ": " + str(exc)
            )
        if not isinstance(record, dict):
            raise ValueError("non-object JSON in " + table + ".jsonl at new line " + str(line_number))
        rows.append(tuple(json_value(record.get(column)) for column in columns))
    return rows


def insert_rows(conn, table, rows):
    if not rows:
        return 0
    columns = [name for name, _ in TABLES[table]]
    placeholders = ", ".join("?" for _ in columns)
    sql = (
        "INSERT INTO "
        + quote_ident(table)
        + " ("
        + ", ".join(quote_ident(name) for name in columns)
        + ") VALUES ("
        + placeholders
        + ")"
    )
    inserted = 0
    for start in range(0, len(rows), BATCH_SIZE):
        chunk = rows[start : start + BATCH_SIZE]
        conn.executemany(sql, chunk)
        inserted += len(chunk)
    return inserted


def table_has_snapshot(conn, table, snapshot_id):
    cursor = conn.execute(
        "SELECT 1 FROM " + quote_ident(table) + " WHERE snapshotId = ? LIMIT 1",
        (snapshot_id,),
    )
    return cursor.fetchone() is not None


def split_rows_by_snapshot(table, rows):
    """Group rows per snapshotId, keeping file order. Tables always carry snapshotId."""
    groups = []
    index = {}
    for row in rows:
        snapshot_id = row[0]
        if snapshot_id not in index:
            index[snapshot_id] = []
            groups.append((snapshot_id, index[snapshot_id]))
        index[snapshot_id].append(row)
    return groups


def import_jsonl(conn, warehouse_dir, state):
    imported = {table: 0 for table in JSONL_TABLES}
    state_tables = state.setdefault("tables", {})
    any_new = False
    for table in JSONL_TABLES:
        path = os.path.join(warehouse_dir, table + ".jsonl")
        entry = state_tables.get(table) or {}
        offset = entry.get("offset")
        if not isinstance(offset, int) or offset < 0:
            offset = 0
        lines, new_offset = read_new_lines(path, offset)
        if not lines:
            if entry.get("offset") != new_offset:
                state_tables[table] = {
                    "offset": new_offset,
                    "lines": int(entry.get("lines") or 0),
                    "file": path,
                }
            continue
        any_new = True
        rows = parse_rows(table, lines)
        inserted = 0
        for snapshot_id, group in split_rows_by_snapshot(table, rows):
            if table_has_snapshot(conn, table, snapshot_id):
                continue
            inserted += insert_rows(conn, table, group)
        imported[table] = inserted
        state_tables[table] = {
            "offset": new_offset,
            "lines": int(entry.get("lines") or 0) + len(lines),
            "file": path,
        }
    if any_new:
        state["updatedAt"] = time.strftime("%Y-%m-%dT%H:%M:%S%z")
    return imported


def table_counts(conn):
    counts = {}
    total = 0
    for table in TABLES:
        count = conn.execute("SELECT COUNT(*) FROM " + quote_ident(table)).fetchone()[0]
        counts[table] = int(count)
        if table in JSONL_TABLES:
            total += int(count)
    counts["total"] = total
    return counts


def emit(payload, exit_code=0):
    sys.stdout.write(json.dumps(payload, ensure_ascii=True) + "\n")
    sys.stdout.flush()
    sys.exit(exit_code)


def main(argv=None):
    parser = argparse.ArgumentParser(add_help=True)
    parser.add_argument("--root", required=True, help="Pipeline root (contains data/)")
    parser.add_argument("--db", default=None, help="Override SQLite database path")
    parser.add_argument("--state", default=None, help="Override import state path")
    parser.add_argument("--json", action="store_true", help="Accepted for compatibility")
    parser.add_argument("--rebuild", action="store_true", help="Drop DB + state, then full import")
    args = parser.parse_args(argv)

    started = time.time()
    try:
        warehouse_dir, db_path, state_path = resolve_paths(args.root, args.db, args.state)
        if not os.path.isdir(warehouse_dir):
            os.makedirs(warehouse_dir)
        if args.rebuild:
            for path in (db_path, state_path):
                if os.path.isfile(path):
                    os.remove(path)
        state = load_state(state_path)
        conn = sqlite3.connect(db_path, timeout=30)
        try:
            conn.execute("PRAGMA busy_timeout = 30000")
            conn.execute("PRAGMA synchronous = NORMAL")
            conn.execute("BEGIN")
            ensure_schema(conn)
            imported = import_jsonl(conn, warehouse_dir, state)
            save_state(state_path, state)
            conn.commit()
            rows = table_counts(conn)
        finally:
            conn.close()
        emit(
            {
                "ok": True,
                "db": db_path,
                "rows": rows,
                "imported": imported,
                "state": state_path,
                "ms": int((time.time() - started) * 1000),
            }
        )
    except Exception as exc:  # noqa: BLE001 - report every failure as JSON
        emit({"ok": False, "error": "DB_IMPORT_FAILED: " + str(exc)}, exit_code=1)


if __name__ == "__main__":
    main()
