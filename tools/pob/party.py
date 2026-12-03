#!/usr/bin/env python3
"""Apply saved support builds to a target build and report DPS/EHP deltas.

Supports are stored once under ``tools/pob/supports/`` and reused for every
target you throw at them.  All maths is done by PoB itself (via party.lua); this
script only resolves links, caches support XML, and formats the report.

Usage::

    # remember a support build (link, share code, poe.ninja page, or .xml path)
    python tools/pob/party.py save <name> <link-or-path>

    python tools/pob/party.py list          # show saved supports
    python tools/pob/party.py <target>      # target vs every saved support
    python tools/pob/party.py <target> <name> [<name> ...]   # vs chosen supports

By default the run forces "max support" conditions on the target (banner
planted, 10 withered stacks) so conditional contributions count at their
ceiling; pass ``--no-max-support`` to use the target's own config instead.

``<target>`` and the support source accept anything ``fetch.py`` accepts.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import subprocess
import sys
import tempfile

import fetch  # same directory

HERE = pathlib.Path(__file__).resolve().parent
SUPPORTS_DIR = HERE / "supports"
MANIFEST = SUPPORTS_DIR / "manifest.json"
PREFERRED_TMP = pathlib.Path(r"E:\LocalTemp\opencode")


def load_manifest() -> dict[str, str]:
    if MANIFEST.is_file():
        return json.loads(MANIFEST.read_text(encoding="utf-8"))
    return {}


def save_manifest(manifest: dict[str, str]) -> None:
    SUPPORTS_DIR.mkdir(parents=True, exist_ok=True)
    MANIFEST.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def materialize(source: str) -> str:
    """Resolve a link/code/path into XML text."""
    kind, payload = fetch.resolve(source)
    if kind == "xml":
        return payload
    if kind == "url":
        payload = fetch.download(payload)
    return fetch.decode_code(payload)


def tmp_xml(text: str, suffix: str) -> pathlib.Path:
    base = PREFERRED_TMP if PREFERRED_TMP.is_dir() else pathlib.Path(tempfile.gettempdir())
    base.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(suffix=suffix, dir=str(base))
    path = pathlib.Path(name)
    path.write_text(text, encoding="utf-8")
    return path


def support_path(name: str) -> pathlib.Path:
    return SUPPORTS_DIR / f"{name}.xml"


def cmd_save(args: argparse.Namespace) -> int:
    xml = materialize(args.source)
    SUPPORTS_DIR.mkdir(parents=True, exist_ok=True)
    support_path(args.name).write_text(xml, encoding="utf-8")
    manifest = load_manifest()
    manifest[args.name] = args.source
    save_manifest(manifest)
    has_export = "<ExportedBuffs" in xml
    note = "" if has_export else "  (no <ExportedBuffs> in file; will be regenerated at run time)"
    print(f"saved support '{args.name}' -> {support_path(args.name)}{note}")
    return 0


def cmd_list(_args: argparse.Namespace) -> int:
    manifest = load_manifest()
    if not manifest:
        print("no supports saved yet; use: python tools/pob/party.py save <name> <link>")
        return 0
    for name, source in manifest.items():
        exists = support_path(name).is_file()
        flag = "" if exists else "  [MISSING FILE]"
        print(f"{name}\t{source}{flag}")
    return 0


def fmt(value) -> str:
    if value is None:
        return "-"
    if isinstance(value, float):
        if abs(value) >= 1000:
            return f"{value:,.0f}"
        return f"{value:,.1f}"
    return str(value)


def pct(value) -> str:
    if value is None:
        return "   n/a"
    return f"{value * 100:+6.1f}%"


def cmd_run(args: argparse.Namespace) -> int:
    manifest = load_manifest()
    names = args.names or list(manifest)
    if not names:
        print("no supports selected and none saved; use: python tools/pob/party.py save <name> <link>", file=sys.stderr)
        return 2

    support_files = []
    for name in names:
        path = support_path(name)
        if not path.is_file():
            print(f"support '{name}' not found at {path}", file=sys.stderr)
            return 2
        support_files.append(path)

    target_path = tmp_xml(materialize(args.target), ".target.xml")

    enemy_res = {}
    for item in (args.enemy_res or []):
        if "=" in item:
            t, v = item.split("=", 1)
            enemy_res[t.strip().lower()] = v.strip()

    cmd = ["bash", str(HERE / "pob.sh"), str(HERE / "party.lua"), str(target_path)]
    cmd += [str(p) for p in support_files]
    cmd.append("--indent")
    if args.top_minions and args.top_minions > 1:
        cmd += ["--top-minions", str(args.top_minions)]
    for c in (args.config or []):
        cmd += ["--config", c]
    if not args.no_max_support:
        cmd.append("--max-support")
    if args.fix_parent_stats:
        cmd.append("--fix-parent-stats")
    if args.fix_party_conditions:
        cmd.append("--fix-party-conditions")
    if args.replace_curses:
        cmd.append("--replace-curses")
    if not args.fix_ally_weapon_buffs:
        cmd.append("--no-fix-ally-weapon-buffs")
    if args.enemy:
        cmd += ["--enemy", args.enemy]
    if args.enemy_level is not None:
        cmd += ["--enemy-level", str(args.enemy_level)]
    if args.enemy_res:
        for t, v in enemy_res.items():
            cmd += ["--enemy-res", f"{t}={v}"]
    if args.main_skill:
        cmd += ["--main-skill", args.main_skill]
    if args.metric:
        for m in args.metric:
            cmd += ["--metric", m]

    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr)
        return proc.returncode

    report = json.loads(proc.stdout)

    # Human summary.
    print(f"target: {report.get('class')} {report.get('ascendancy') or ''} "
          f"(lvl {report.get('level')})  main skill: {report.get('mainSkill')}"
          + ("  [auto: max DPS]" if report.get("mainSkillAuto") else "")
          + (f"  [top-{report.get('topMinions')} minions]" if (report.get("topMinions") or 1) > 1 else ""))
    if report.get("maxSupport"):
        print("mode: max support (BannerPlanted on, Withered stacks 10, curse limit raised)")
    if report.get("fixParentStats"):
        print("fix: per-stat-to-parent mods (Blackened Heart) flattened from support stats")
    if report.get("fixPartyConditions"):
        print("fix: bare Condition:X added so conditional enemy mods (Malice) apply")
    if report.get("fixAllyWeaponBuffs"):
        print("fix: 25% of support main-hand weapon damage added to allies/minions (Watch How I Do It)")
    enemy = report.get("enemy") or {}
    if enemy:
        print(f"enemy: {enemy.get('isBoss')} lvl {enemy.get('level')}  "
              f"res fire={enemy.get('fireResist')} cold={enemy.get('coldResist')} "
              f"lightning={enemy.get('lightningResist')} chaos={enemy.get('chaosResist')}")
    base = report["base"]
    dps_keys = [k for k in ("TotalDPS", "Minion.TotalDPS", "WithDotDPS", "CombinedDPS", "Minion.CombinedDPS", "FullDPS") if k in base]
    ehp_keys = [k for k in ("TotalEHP", "EHPSurvivalTime") if k in base]
    show = dps_keys + ehp_keys
    print(f"\nbaseline: " + "  ".join(f"{k}={fmt(base[k])}" for k in show))
    for entry in report["supports"]:
        print(f"\n+ {pathlib.Path(entry['support']).stem}  (applied: {', '.join(entry['appliedBuffs']) or 'nothing'})")
        if entry.get("replacedCurses"):
            print(f"    replaced target curses: {', '.join(entry['replacedCurses'])}")
        for k in show:
            m = entry["metrics"].get(k)
            d = entry["delta"].get(k)
            print(f"    {k:<20} {fmt(m):>14}  {pct(d)}")
    return 0


def cmd_breakdown(args: argparse.Namespace) -> int:
    manifest = load_manifest()
    path = support_path(args.support)
    if not path.is_file():
        print(f"support '{args.support}' not found at {path}", file=sys.stderr)
        return 2

    target_path = tmp_xml(materialize(args.target), ".target.xml")
    enemy_res = {}
    for item in (args.enemy_res or []):
        if "=" in item:
            t, v = item.split("=", 1)
            enemy_res[t.strip().lower()] = v.strip()
    cmd = ["bash", str(HERE / "pob.sh"), str(HERE / "party_breakdown.lua"),
           str(target_path), str(path), "--indent"]
    for c in (args.config or []):
        cmd += ["--config", c]
    if not args.no_max_support:
        cmd.append("--max-support")
    if args.fix_parent_stats:
        cmd.append("--fix-parent-stats")
    if args.fix_party_conditions:
        cmd.append("--fix-party-conditions")
    if args.replace_curses:
        cmd.append("--replace-curses")
    if not args.fix_ally_weapon_buffs:
        cmd.append("--no-fix-ally-weapon-buffs")
    if args.enemy:
        cmd += ["--enemy", args.enemy]
    if args.enemy_level is not None:
        cmd += ["--enemy-level", str(args.enemy_level)]
    for t, v in enemy_res.items():
        cmd += ["--enemy-res", f"{t}={v}"]
    if args.main_skill:
        cmd += ["--main-skill", args.main_skill]
    if args.metric:
        for m in args.metric:
            cmd += ["--metric", m]

    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0:
        sys.stderr.write(proc.stderr)
        return proc.returncode

    report = json.loads(proc.stdout)
    base = report["base"]
    print(f"target: {report.get('mainSkill')}  (support: {args.support}"
          + ("  [auto: max DPS]" if report.get("mainSkillAuto") else "") + ")")
    if report.get("maxSupport"):
        print("mode: max support (BannerPlanted on, Withered stacks 10, curse limit raised)")
    if report.get("fixParentStats"):
        print("fix: per-stat-to-parent mods (Blackened Heart) flattened from support stats")
    if report.get("fixPartyConditions"):
        print("fix: bare Condition:X added so conditional enemy mods (Malice) apply")
    if report.get("fixAllyWeaponBuffs"):
        print("fix: 25% of support main-hand weapon damage added to allies/minions (Watch How I Do It)")
    enemy = report.get("enemy") or {}
    if enemy:
        print(f"enemy: {enemy.get('isBoss')} lvl {enemy.get('level')}  "
              f"res fire={enemy.get('fireResist')} cold={enemy.get('coldResist')} "
              f"lightning={enemy.get('lightningResist')} chaos={enemy.get('chaosResist')}")
    def _eff(m):
        return max(m.get("TotalDPS") or 0, m.get("Minion.TotalDPS") or 0)

    def _effd(d):
        return d.get("Minion.TotalDPS") if d.get("Minion.TotalDPS") is not None else d.get("TotalDPS")

    print(f"baseline: " + "  ".join(f"{k}={fmt(base[k])}" for k in base)
          + f"  EffDPS={fmt(_eff(base))}")

    units = [u for u in report["units"] if "delta" in u]
    units.sort(key=lambda u: (_effd(u["delta"]) or 0), reverse=True)
    print(f"\n{'unit':<48}{'DPS':>14}{'ΔDPS':>9}{'EHP':>12}{'ΔEHP':>8}")
    for u in units:
        m, d = u.get("metrics", {}), u["delta"]
        label = f"[{u['type']}] {u['label']}"
        if len(label) > 47:
            label = label[:46] + "…"
        print(f"{label:<48}{fmt(_eff(m)):>14}{pct(_effd(d)):>9}"
              f"{fmt(m.get('TotalEHP')):>12}{pct(d.get('TotalEHP')):>8}")
    return 0


def main() -> int:
    argv = sys.argv[1:]
    if not argv:
        print(__doc__, file=sys.stderr)
        return 2

    if argv[0] == "save":
        ap = argparse.ArgumentParser(prog="party.py save")
        ap.add_argument("name")
        ap.add_argument("source")
        return cmd_save(ap.parse_args(argv[1:]))
    if argv[0] == "list":
        return cmd_list(argparse.Namespace())
    if argv[0] == "breakdown":
        ap = argparse.ArgumentParser(prog="party.py breakdown")
        ap.add_argument("target")
        ap.add_argument("support", help="saved support name")
        ap.add_argument("--main-skill")
        ap.add_argument("--no-max-support", action="store_true")
        ap.add_argument("--fix-parent-stats", action=argparse.BooleanOptionalAction, default=True)
        ap.add_argument("--fix-party-conditions", action=argparse.BooleanOptionalAction, default=True)
        ap.add_argument("--replace-curses", action=argparse.BooleanOptionalAction, default=True)
        ap.add_argument("--fix-ally-weapon-buffs", action=argparse.BooleanOptionalAction, default=True)
        ap.add_argument("--enemy", default=None)
        ap.add_argument("--enemy-level", type=int, default=None)
        ap.add_argument("--enemy-res", action="append", default=[], metavar="TYPE=VALUE")
        ap.add_argument("--config", action="append", default=[], metavar="KEY=VALUE")
        ap.add_argument("--metric", action="append")
        return cmd_breakdown(ap.parse_args(argv[1:]))

    ap = argparse.ArgumentParser(prog="party.py", description="run a target against saved supports")
    ap.add_argument("target")
    ap.add_argument("names", nargs="*")
    ap.add_argument("--metric", action="append")
    ap.add_argument("--no-max-support", action="store_true",
                    help="use the target's own config instead of forcing max support "
                         "(banner planted, 10 withered stacks)")
    ap.add_argument("--main-skill", help="use this skill as the target's main skill "
                                         "(e.g. Fireball) instead of the saved one")
    ap.add_argument("--fix-parent-stats", action=argparse.BooleanOptionalAction, default=True,
                    help="flatten per-stat-to-parent mods (e.g. Blackened Heart) using "
                         "the support's own stats (default: on; --no-fix-parent-stats to disable)")
    ap.add_argument("--fix-party-conditions", action=argparse.BooleanOptionalAction, default=True,
                    help="add bare Condition:X so conditional enemy mods (Malice) apply "
                         "(default: on; --no-fix-party-conditions to disable)")
    ap.add_argument("--replace-curses", action=argparse.BooleanOptionalAction, default=True,
                    help="disable the target's own curse gem when the support brings the same "
                         "curse, so the support's version takes the slot "
                         "(default: on; --no-replace-curses to disable)")
    ap.add_argument("--fix-ally-weapon-buffs", action=argparse.BooleanOptionalAction, default=True,
                    help="add 25%% of the support's main-hand weapon damage as flat added "
                         "damage to allies/minions (Watch How I Do It) (default: on)")
    ap.add_argument("--enemy", default=None,
                    help="enemy type: None/Boss/Pinnacle/Uber (default: Boss)")
    ap.add_argument("--top-minions", type=int, default=1,
                    help="for minion builds: sum the top-N minion groups by damage (default: 1)")
    ap.add_argument("--config", action="append", default=[], metavar="KEY=VALUE",
                    help="override a config input, e.g. purpleFlameStacks=10 (repeatable)")
    ap.add_argument("--enemy-level", type=int, default=None,
                    help="enemy level (default: 82)")
    ap.add_argument("--enemy-res", action="append", default=[], metavar="TYPE=VALUE",
                    help="override an enemy resistance, e.g. fire=40 (repeatable)")
    return cmd_run(ap.parse_args(argv))


if __name__ == "__main__":
    sys.exit(main())