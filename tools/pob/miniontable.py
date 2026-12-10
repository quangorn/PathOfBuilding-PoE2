#!/usr/bin/env python3
"""Combine skillscan.lua --minions + --spectre output into one base-per-hit table.

Ranks summon gems and spectres by their base damage per hit at gem level 40
(minion level 80), and by the relative gain a fixed amount of added flat damage
gives each.

Columns:
  raw = flatBase (PhysicalMinBase avg) - PoB's monster base per hit.
  fix% = spectre/beast "Hidden Level Scaling" (SpectreBeastDamageFixup) that is
         applied as a Damage MORE (CalcPerform.lua:1093) but is NOT in PhysicalMinBase.
  eff = raw * (1 + hiddenDamageFixup) - the fair cross-type base per hit.
  gain% = delta * addedMult / raw * 100 - the relative damage gain per use of the
          added flat (the skill's own multiplier and the hidden scaling cancel).
          addedMult is PoB's AddedDamage MORE: = damage coeff for attack minions,
          1 for spectres/Companions/spells; a spell minion never receives added
          attack damage, so its gain is 0.

Usage:
    tools/pob/pob.sh tools/pob/skillscan.lua --minions \
        --spectre="Gargantuan Wasp" --spectre="Powered Zealot" \
      | python tools/pob/miniontable.py [--delta 313]
    python tools/pob/miniontable.py --file minions40.json --delta 313
"""

import argparse
import json
import sys


def add_row(rows, gem, m, kind, variant=None):
    if not m or not m.get("flatBase"):
        return
    fix = m.get("hiddenDamageFixup") or 0
    rows.append({
        "gem": gem, "minion": m.get("name"), "kind": kind,
        "raw": m["flatBase"], "eff": m["flatBase"] * (1 + fix),
        "lo": m.get("baseMin"), "hi": m.get("baseMax"),
        "coeff": m.get("damage"), "atk": m.get("attackTime"),
        "speed": m.get("speed"), "fix": fix, "variant": variant,
        "addedMult": m.get("addedMult", 1), "isAttack": m.get("isAttack"),
    })


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--file", help="JSON from skillscan.lua; default is stdin")
    ap.add_argument("--delta", type=float, default=313,
                    help="added flat damage per use (default 313)")
    ap.add_argument("--sort", choices=["gain", "base"], default="gain",
                    help="sort by gain%% (default) or by eff base per hit")
    args = ap.parse_args()

    text = open(args.file, encoding="utf-8").read() if args.file else sys.stdin.read()
    report = json.loads(text)

    rows = []
    for entry in report.get("results", []):
        add_row(rows, entry["name"], entry.get("minion"), "summon")
    for spec in report.get("spectres", []):
        entry = spec.get("entry")
        if not entry:
            continue
        m = entry.get("minion")
        add_row(rows, "Spectre: " + (m.get("name") if m else spec.get("id", "")),
                m, "spectre", spec.get("id", "").split("/")[-1])

    for r in rows:
        r["gain"] = (args.delta * r["addedMult"] / r["raw"] * 100) if r["isAttack"] else 0.0

    key = (lambda r: r["gain"]) if args.sort == "gain" else (lambda r: r["eff"])
    rows.sort(key=key, reverse=True)

    print(f"BASE DAMAGE PER HIT & +{args.delta:g} FLAT GAIN - summon gems & spectres "
          f"at gem level 40 (minion lvl 80)")
    header = (f"{'#':<3} {'Summon gem / Spectre':<30} {'Minion':<24} {'raw base':>9} {'x':>5} "
              f"{'fix%':>5} {'eff base':>9} {'addMult':>7} {'+gain%':>7} {'atkTime':>8} {'spd/s':>6}")
    print(header)
    print("-" * len(header))
    for i, r in enumerate(rows, 1):
        tag = "" if r["kind"] == "summon" else " *"
        name = r["gem"]
        if r["kind"] == "spectre" and "Zealot" in name:
            name += " (" + (r["variant"].replace("VaalZealot", "").replace("Lightning", "") or "?") + ")"
        gain = f"{r['gain']:.2f}" if r["isAttack"] else "n/a"
        print(f"{i:<3} {name:<30} {str(r['minion']):<24} {r['raw']:>9.1f} {r['coeff']:>5.2f} "
              f"{r['fix']*100:>5.0f} {r['eff']:>9.1f} {r['addedMult']:>7.2f} {gain:>7} "
              f"{r['atk']:>8.3f} {(r['speed'] or 0):>6.2f}{tag}")
    print("-" * len(header))
    print(f"* = spectre (Raise Spectre).  gain% = {args.delta:g} * addMult / raw base; the skill's own "
          "multiplier and hidden scaling cancel.")
    print("addMult = PoB AddedDamage MORE (= damage coeff for attack minions, 1 for spectres/spells); "
          "a spell minion gets n/a (added attack damage does not reach it).")


main()