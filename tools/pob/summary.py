#!/usr/bin/env python3
"""Render `probe.lua` JSON as a comparison table.

    python tools/pob/fetch.py <link> -o /tmp/build.xml
    luajit ../tools/pob/boot.lua ../tools/pob/probe.lua /tmp/build.xml --item a.txt --item b.txt \
        | python tools/pob/summary.py

Reads JSON from stdin (or a file given as the first argument) and prints one row
per candidate item with the DPS delta against the build's current item.
"""
from __future__ import annotations

import json
import pathlib
import sys

DEFAULT_COLUMNS = ["TotalDPS", "TotalEHP"]


def fmt(value: float) -> str:
    if abs(value) >= 1000:
        return f"{value:,.0f}"
    if abs(value) >= 10:
        return f"{value:,.1f}"
    return f"{value:,.2f}"


def fmt_delta(value: float | None) -> str:
    if value is None:
        return "-"
    return f"{value * 100:+.2f}%"


def main() -> int:
    source = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else None
    text = source.read_text(encoding="utf-8") if source else sys.stdin.read()
    report = json.loads(text)

    columns = DEFAULT_COLUMNS
    base = report.get("base", {})
    rows = report.get("items", [])

    header = f"{'item':<34}{'slot':<12}"
    for col in columns:
        header += f"{col:>12}{'Δ%':>10}"
    print(header)
    print("-" * len(header))

    print(f"{'(current)':<34}{'-':<12}", end="")
    for col in columns:
        print(f"{fmt(base[col]):>12}{'-':>10}", end="")
    print()

    for row in rows:
        if "error" in row:
            print(f"{row['item']:<34}{row['slot']:<12}  error: {row['error'][:60]}")
            continue
        label = (row.get("name") or row["item"])[:33]
        print(f"{label:<34}{row['slot']:<12}", end="")
        for col in columns:
            value = row.get("metrics", {}).get(col)
            delta = row.get("delta", {}).get(col)
            print(f"{fmt(value) if value is not None else '-':>12}{fmt_delta(delta):>10}", end="")
        print()

    tree = report.get("tree") or {}
    if tree:
        print(f"tree: {tree.get('version')} (latest {tree.get('latest')}), "
              f"nodes {tree.get('allocatedNodes')}/{tree.get('declaredNodes')}, "
              f"target {tree.get('targetVersion')}")

    config = report.get("config") or {}
    interesting = {k: v for k, v in config.items() if k in {
        "enemyIsBoss", "enemyLevel", "conditionStationary", "configPowerCharges",
        "configFrenzyCharges", "configEnduranceCharges", "multiplierToTarget"}}
    if interesting:
        print()
        print("config:", ", ".join(f"{k}={v}" for k, v in sorted(interesting.items())))
    return 0


if __name__ == "__main__":
    sys.exit(main())