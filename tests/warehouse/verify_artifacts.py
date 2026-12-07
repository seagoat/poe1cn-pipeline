#!/usr/bin/env python
"""Independent verifier for the PoE1 CN warehouse artifacts (tests only).

Used by tests/warehouse/run-tests.ps1. Reads the JSONL warehouse tables and
checks that the SQLite mirror / CSV exports agree with them.

Usage:
    python verify_artifacts.py --root <root> --check db  --json
    python verify_artifacts.py --root <root> --check csv --json
    python verify_artifacts.py --root <root> --create-legacy-db --json

--create-legacy-db is a test helper: it creates data/warehouse/poe1cn.db with the
schema 1 items table (no x/y/w/h) so the upgrade path (ALTER TABLE) can be tested.

Prints {"ok": bool, "checks": {name: {"ok": bool, "detail": "..."}}} and exits
with code 1 when any check failed.
"""

import argparse
import csv
import json
import os
import sqlite3
import sys

sys.stdout.reconfigure(encoding="utf-8", errors="replace")

EXPECTED_COLUMNS = {
    "snapshots": [
        "snapshotId", "time", "ok", "characterName", "level", "league",
        "equipment", "inventory", "treeJewels", "stashTabs", "stashItems",
        "passiveNodes", "gold",
    ],
    "characters": [
        "snapshotId", "time", "characterName", "level", "className", "league",
        "gold", "equipmentKeysJson",
    ],
    "items": [
        "snapshotId", "time", "itemKey", "locationKind", "slot", "inventoryId",
        "tabIndex", "tabName", "rarity", "typeLine", "name", "ilvl", "corrupted",
        "links", "stackSize", "modsTextJson", "x", "y", "w", "h",
    ],
    "events": [
        "snapshotId", "time", "event", "itemKey", "typeLine", "rarity", "ilvl",
        "fromJson", "toJson", "delta",
    ],
    "prices": ["time", "league", "itemKey", "typeLine", "source", "amount", "currency"],
}
JSONL_TABLES = ("snapshots", "characters", "items", "events")
ITEM_INDEX_COLUMNS = ("itemKey", "typeLine", "snapshotId", "time")
CSV_FIELDS = {
    "snapshots": EXPECTED_COLUMNS["snapshots"],
    "characters": EXPECTED_COLUMNS["characters"],
    "items": [column if column != "modsTextJson" else "modsText" for column in EXPECTED_COLUMNS["items"]],
    "events": EXPECTED_COLUMNS["events"],
}


class Checks:
    def __init__(self):
        self.checks = {}

    def add(self, name, ok, detail=""):
        self.checks[name] = {"ok": bool(ok), "detail": str(detail)}

    def result(self):
        failed = [name for name, item in self.checks.items() if not item["ok"]]
        return {"ok": not failed, "checks": self.checks, "failed": failed}


# Schema 1 items table: used by --create-legacy-db to exercise the ALTER TABLE
# migration path of tools/warehouse_db.py.
LEGACY_ITEMS_COLUMNS = [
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
]


def create_legacy_db(root):
    """Test helper: create a schema 1 warehouse DB (items table without coordinates)."""
    checks = Checks()
    warehouse_dir = os.path.join(root, "data", "warehouse")
    if not os.path.isdir(warehouse_dir):
        os.makedirs(warehouse_dir)
    db_path = os.path.join(warehouse_dir, "poe1cn.db")
    if os.path.isfile(db_path):
        os.remove(db_path)
    connection = sqlite3.connect(db_path)
    try:
        column_sql = ", ".join('"%s" %s' % (name, col_type) for name, col_type in LEGACY_ITEMS_COLUMNS)
        connection.execute("CREATE TABLE items (" + column_sql + ")")
        connection.execute("PRAGMA user_version = 1")
        connection.commit()
    finally:
        connection.close()
    checks.add("legacy_db_created", os.path.isfile(db_path), db_path)
    checks.add("legacy_db_schema_version", True, "1")
    return checks.result()


def jsonl_path(root, table):
    return os.path.join(root, "data", "warehouse", table + ".jsonl")


def count_jsonl(root, table):
    path = jsonl_path(root, table)
    if not os.path.isfile(path):
        return 0
    total = 0
    with open(path, "rb") as handle:
        for _ in handle:
            total += 1
    return total


def read_jsonl(root, table):
    path = jsonl_path(root, table)
    rows = []
    if not os.path.isfile(path):
        return rows
    with open(path, "r", encoding="utf-8-sig") as handle:
        for line in handle:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    return rows


def check_db(root):
    checks = Checks()
    db_path = os.path.join(root, "data", "warehouse", "poe1cn.db")
    checks.add("db_file_exists", os.path.isfile(db_path), db_path)
    if not os.path.isfile(db_path):
        return checks.result()
    connection = sqlite3.connect(db_path)
    try:
        tables = {
            row[0]
            for row in connection.execute(
                "SELECT name FROM sqlite_master WHERE type='table'"
            )
        }
        checks.add(
            "db_tables",
            {"snapshots", "characters", "items", "events", "prices"} <= tables,
            ",".join(sorted(tables)),
        )
        for table, expected in EXPECTED_COLUMNS.items():
            actual = [
                row[1]
                for row in connection.execute('PRAGMA table_info("%s")' % table)
            ]
            checks.add("db_columns_" + table, actual == expected, "|".join(actual))
        schema_version = connection.execute("PRAGMA user_version").fetchone()[0]
        checks.add("db_schema_version", int(schema_version) >= 2, str(schema_version))
        # Grid placement (schema 2): x/y/w/h are either all NULL (raw response was
        # compressed away) or plausible grid values.
        coord_x_pairs_bad = connection.execute(
            "SELECT COUNT(*) FROM items WHERE (x IS NULL) <> (y IS NULL)"
        ).fetchone()[0]
        checks.add(
            "db_items_xy_pairs", coord_x_pairs_bad == 0, str(coord_x_pairs_bad) + " bad"
        )
        coord_wh_pairs_bad = connection.execute(
            "SELECT COUNT(*) FROM items WHERE (w IS NULL) <> (h IS NULL)"
        ).fetchone()[0]
        checks.add(
            "db_items_wh_pairs", coord_wh_pairs_bad == 0, str(coord_wh_pairs_bad) + " bad"
        )
        coord_bad = connection.execute(
            "SELECT COUNT(*) FROM items WHERE w IS NOT NULL AND "
            "(w < 1 OR h < 1 OR x IS NULL OR y IS NULL OR x < 0 OR y < 0)"
        ).fetchone()[0]
        coord_total = connection.execute(
            "SELECT COUNT(*) FROM items WHERE w IS NOT NULL"
        ).fetchone()[0]
        checks.add(
            "db_items_coords",
            coord_bad == 0,
            str(coord_bad) + " bad of " + str(coord_total) + " placed",
        )
        db_counts = {}
        for table in EXPECTED_COLUMNS:
            db_counts[table] = connection.execute(
                'SELECT COUNT(*) FROM "%s"' % table
            ).fetchone()[0]
        jsonl_counts = {table: count_jsonl(root, table) for table in JSONL_TABLES}
        counts_ok = all(db_counts[table] == jsonl_counts[table] for table in JSONL_TABLES)
        checks.add(
            "db_counts_match_jsonl",
            counts_ok,
            "db=" + json.dumps(db_counts) + " jsonl=" + json.dumps(jsonl_counts),
        )
        # Every indexed column must be covered by at least one index.
        indexes = {}
        for table in ("snapshots", "characters", "items", "events"):
            covered = {}
            for row in connection.execute('PRAGMA index_list("%s")' % table):
                index_name = row[1]
                for info in connection.execute('PRAGMA index_info("%s")' % index_name):
                    covered.setdefault(row[1], []).append(info[2])
            indexes[table] = covered
        item_columns = set()
        for columns in indexes.get("items", {}).values():
            item_columns.update(columns)
        checks.add(
            "db_items_indexes",
            set(ITEM_INDEX_COLUMNS) <= item_columns,
            ",".join(sorted(item_columns)),
        )
        event_columns = set()
        for columns in indexes.get("events", {}).values():
            event_columns.update(columns)
        checks.add(
            "db_events_indexes",
            {"itemKey", "snapshotId", "time"} <= event_columns,
            ",".join(sorted(event_columns)),
        )
        snapshot_columns = set()
        for columns in indexes.get("snapshots", {}).values():
            snapshot_columns.update(columns)
        checks.add(
            "db_snapshots_indexes",
            {"snapshotId", "time"} <= snapshot_columns,
            ",".join(sorted(snapshot_columns)),
        )
        distinct_snapshots = connection.execute(
            "SELECT COUNT(DISTINCT snapshotId) FROM snapshots"
        ).fetchone()[0]
        total_snapshots = connection.execute("SELECT COUNT(*) FROM snapshots").fetchone()[0]
        checks.add(
            "db_snapshot_ids_unique",
            distinct_snapshots == total_snapshots,
            str(distinct_snapshots) + "/" + str(total_snapshots),
        )
        # items: equipment rows have a NULL tabIndex, stash rows have an integer one.
        null_tab_equipment = connection.execute(
            "SELECT COUNT(*) FROM items WHERE locationKind='equipment' AND tabIndex IS NULL"
        ).fetchone()[0]
        equipment_total = connection.execute(
            "SELECT COUNT(*) FROM items WHERE locationKind='equipment'"
        ).fetchone()[0]
        checks.add(
            "db_items_equipment_tabindex_null",
            equipment_total == 0 or null_tab_equipment == equipment_total,
            str(null_tab_equipment) + "/" + str(equipment_total),
        )
        stash_tab_indexed = connection.execute(
            "SELECT COUNT(*) FROM items WHERE locationKind='stash' AND tabIndex IS NOT NULL"
        ).fetchone()[0]
        stash_total = connection.execute(
            "SELECT COUNT(*) FROM items WHERE locationKind='stash'"
        ).fetchone()[0]
        checks.add(
            "db_items_stash_tabindex",
            stash_total == 0 or stash_tab_indexed == stash_total,
            str(stash_tab_indexed) + "/" + str(stash_total),
        )
        # modsTextJson must stay a parseable JSON array string.
        bad_mods = 0
        checked_mods = 0
        for row in connection.execute(
            "SELECT modsTextJson FROM items WHERE modsTextJson IS NOT NULL"
        ):
            checked_mods += 1
            try:
                value = json.loads(row[0])
                if not isinstance(value, list):
                    bad_mods += 1
            except ValueError:
                bad_mods += 1
        checks.add(
            "db_items_mods_json",
            bad_mods == 0,
            str(bad_mods) + " bad of " + str(checked_mods),
        )
        # corrupted / ok stored as 0/1 integers.
        bad_bool = connection.execute(
            "SELECT COUNT(*) FROM items WHERE corrupted NOT IN (0,1)"
        ).fetchone()[0]
        checks.add("db_items_corrupted_bool", bad_bool == 0, str(bad_bool) + " bad")
        # events: fromJson / toJson are NULL or valid JSON.
        bad_event_json = 0
        checked_events = 0
        for row in connection.execute("SELECT fromJson, toJson FROM events"):
            checked_events += 1
            for value in row:
                if value is None:
                    continue
                try:
                    json.loads(value)
                except ValueError:
                    bad_event_json += 1
        checks.add(
            "db_events_json_columns",
            bad_event_json == 0,
            str(bad_event_json) + " bad of " + str(checked_events),
        )
        # characters: equipmentKeysJson parses to an object.
        bad_chars = 0
        checked_chars = 0
        equipment_keys_count = 0
        for row in connection.execute("SELECT equipmentKeysJson FROM characters"):
            checked_chars += 1
            if row[0] is None:
                bad_chars += 1
                continue
            try:
                value = json.loads(row[0])
            except ValueError:
                bad_chars += 1
                continue
            if not isinstance(value, dict):
                bad_chars += 1
                continue
            equipment_keys_count = max(equipment_keys_count, len(value))
        checks.add(
            "db_characters_equipment_keys",
            bad_chars == 0,
            "bad=" + str(bad_chars) + " max_keys=" + str(equipment_keys_count),
        )
        checks.add(
            "db_snapshots_ok_flags",
            connection.execute(
                "SELECT COUNT(*) FROM snapshots WHERE ok NOT IN (0,1)"
            ).fetchone()[0]
            == 0,
            "",
        )
        rows = {
            "snapshots": db_counts["snapshots"],
            "characters": db_counts["characters"],
            "items": db_counts["items"],
            "events": db_counts["events"],
            "prices": db_counts["prices"],
        }
        checks.add("db_row_counts", True, json.dumps(rows))
    finally:
        connection.close()
    return checks.result()


def check_csv(root):
    checks = Checks()
    exports_dir = os.path.join(root, "data", "exports")
    files = sorted(
        name for name in os.listdir(exports_dir) if name.lower().endswith(".csv")
    ) if os.path.isdir(exports_dir) else []
    checks.add("csv_files", len(files) == 4, ",".join(files))
    if len(files) != 4:
        return checks.result()
    for table in JSONL_TABLES:
        path = os.path.join(exports_dir, table + ".csv")
        checks.add("csv_" + table + "_exists", os.path.isfile(path), path)
        if not os.path.isfile(path):
            continue
        with open(path, "rb") as handle:
            raw = handle.read()
        checks.add(
            "csv_" + table + "_utf8_bom",
            raw[:3] == b"\xef\xbb\xbf",
            raw[:3].hex(),
        )
        try:
            with open(path, "r", encoding="utf-8-sig", newline="") as handle:
                reader = csv.reader(handle)
                rows = list(reader)
        except (OSError, UnicodeDecodeError, csv.Error) as exc:
            checks.add("csv_" + table + "_parses", False, str(exc))
            continue
        header = rows[0] if rows else []
        data_rows = rows[1:]
        checks.add(
            "csv_" + table + "_header",
            header == CSV_FIELDS[table],
            "|".join(header),
        )
        ragged = [index for index, row in enumerate(data_rows) if len(row) != len(header)]
        checks.add(
            "csv_" + table + "_columns_consistent",
            len(ragged) == 0,
            str(len(ragged)) + " ragged",
        )
        checks.add(
            "csv_" + table + "_row_count",
            len(data_rows) == count_jsonl(root, table),
            str(len(data_rows)) + " vs " + str(count_jsonl(root, table)),
        )
    # items.csv specifics: readable Chinese text, flattened mods column.
    items_path = os.path.join(exports_dir, "items.csv")
    if os.path.isfile(items_path):
        with open(items_path, "r", encoding="utf-8-sig", newline="") as handle:
            rows = list(csv.DictReader(handle))
        cjk_rows = 0
        mods_rows = 0
        equipment_empty_tab = 0
        stash_numeric_tab = 0
        for row in rows:
            for key in ("typeLine", "name", "tabName"):
                value = row.get(key) or ""
                if any(ord(char) > 127 for char in value):
                    cjk_rows += 1
                    break
            mods_text = row.get("modsText") or ""
            if mods_text.strip():
                mods_rows += 1
            tab_value = (row.get("tabIndex") or "").strip()
            if row.get("locationKind") == "equipment" and tab_value == "":
                equipment_empty_tab += 1
            if row.get("locationKind") == "stash" and tab_value.isdigit():
                stash_numeric_tab += 1
        checks.add(
            "csv_items_cjk_readable",
            (not rows) or cjk_rows >= 10,
            str(cjk_rows) + " cjk rows",
        )
        checks.add(
            "csv_items_mods_readable",
            (not rows) or mods_rows >= 10,
            str(mods_rows) + " mods rows",
        )
        checks.add(
            "csv_items_equipment_tab_empty",
            (not rows) or equipment_empty_tab >= 17,
            str(equipment_empty_tab),
        )
        checks.add(
            "csv_items_stash_tab_numeric",
            (not rows) or stash_numeric_tab >= 100,
            str(stash_numeric_tab),
        )
        coord_rows = 0
        bad_coords = 0
        for row in rows:
            w_text = (row.get("w") or "").strip()
            h_text = (row.get("h") or "").strip()
            if w_text == "" and h_text == "":
                continue
            coord_rows += 1
            try:
                if int(w_text) < 1 or int(h_text) < 1:
                    bad_coords += 1
            except ValueError:
                bad_coords += 1
        checks.add(
            "csv_items_coords_numeric",
            bad_coords == 0,
            str(bad_coords) + " bad of " + str(coord_rows),
        )
    return checks.result()


def main(argv=None):
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", required=True)
    parser.add_argument("--check", choices=("db", "csv"))
    parser.add_argument("--create-legacy-db", action="store_true")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)
    if args.create_legacy_db:
        result = create_legacy_db(args.root)
    elif args.check == "db":
        result = check_db(args.root)
    elif args.check == "csv":
        result = check_csv(args.root)
    else:
        parser.error("pass --check db, --check csv or --create-legacy-db")
        return
    sys.stdout.write(json.dumps(result, ensure_ascii=True) + "\n")
    sys.stdout.flush()
    sys.exit(0 if result["ok"] else 1)


if __name__ == "__main__":
    main()
