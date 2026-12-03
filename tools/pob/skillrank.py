#!/usr/bin/env python3
"""Rank skills by how much a fixed amount of added flat damage gains them.

Reads the JSON that tools/pob/skillscan.lua prints and ranks two lists: weapon
bases (for attacks) and minions.

The added flat damage lands in `addedMin` of
`baseMin = (weaponFlat + added * addedMult) * baseMultiplier`
(src/Modules/CalcOffence.lua:4135), so the relative gain is
`delta * addedMult / (flatBase + added * addedMult)`: the skill's own percentage
multiplier cancels, and only the flat base matters.  PoB currently has no
producers of the added damage multiplier (`AddedDamage` in ModCache.lua), so
`addedMult = 1` and the ranking is purely by the flat base.

For attacks the flat base is the weapon's damage: every attack skill that can
wield the same weapon type gets exactly the same percentage, so the useful
answer is which weapon has the lowest damage, not which skill.  Skills that do
not use a weapon (unarmed, concoctions) have a small internal base and are
listed separately.

For minions the flat base is the monster's own base damage, so the ranking is by
minion.

Usage:
    tools/pob/pob.sh tools/pob/skillscan.lua --all | python tools/pob/skillrank.py
    python tools/pob/skillrank.py --file all.json --top 10 --delta 200
"""

import argparse
import json
import sys

ARGS = None
GAIN_COL = "+delta ="


def gain(delta, flat, mult=1.0):
    # baseMin = (flat + added * addedMult) * baseMultiplier  (CalcOffence.lua:4135),
    # so `delta` flat damage increases the damage of one use by delta * addedMult / flat:
    # the skill's own percentage multiplier cancels, only the flat base and the added
    # damage multiplier matter.
    return delta * mult / flat * 100


def fmt_speed(value, attack_time=None):
    if value is None:
        return "n/a"
    # Djinns have attackTime 0: they cast, so there is no attack rate to show.
    if attack_time == 0:
        return "n/a (cast)"
    return f"{value:.2f}/s"


def weapon_table(weapons, results, top):
    """One row per weapon base, ranked by the flat base the added damage lands in."""
    users = {}
    for entry in results:
        if entry.get("minion"):
            continue
        base = entry.get("weaponBase")
        if not base:
            continue
        users.setdefault(base, []).append((entry["name"], entry.get("addedMult", 1)))
    rows = []
    for w in weapons:
        flat = w["flatAvg"]
        if not flat:
            continue
        mults = sorted({m for _, m in users.get(w["base"], [])})
        rows.append({
            "type": w["type"], "base": w["base"], "base_avg": w["baseAvg"],
            "flat": flat, "mults": mults, "runes": w.get("runesApplied"),
            "gain": gain(ARGS.delta, flat, mults[0] if mults else 1),
            "speed": w["attackRate"],
            "users": [n for n, _ in users.get(w["base"], [])],
        })
    rows.sort(key=lambda r: r["gain"], reverse=True)
    print(f"ATTACKS: weapon bases, ranked by the gain of +{ARGS.delta:g} flat damage per use "
          "(the skill's own multiplier cancels)")
    header = (f"{'#':<3} {'Weapon type':<14} {'Base':<24} {'Base avg':>9} {'Flat base':>10} {'Runes':>5} "
              f"{GAIN_COL:>13} {'Atk spd':>8}  Attack skills on this base")
    print(header)
    print("-" * len(header))
    for rank, row in enumerate(rows[:top], 1):
        users = row["users"]
        sample = ", ".join(sorted(users)[:4])
        if len(users) > 4:
            sample += f" (+{len(users) - 4})"
        print(f"{rank:<3} {row['type']:<14} {row['base']:<24} {row['base_avg']:>9.1f} "
              f"{row['flat']:>10.2f} {str(row['runes']):>5} {row['gain']:>12.2f}% "
              f"{row['speed']:>8.2f}  {sample}")
    print(f"\n{len(rows)} weapon bases have attack skills assigned; the gain is the same for every"
          "\nskill that wields the same base, because the skill's multiplier cancels.")
    flats = [r["flat"] for r in rows]
    ties = sorted({f for f in flats if flats.count(f) > 1})
    if ties:
        print("Tied flat bases (identical gain, order between them is alphabetical by weapon type): "
              + ", ".join(f"{f:.2f}" for f in ties))
    print()


def minion_table(results, top, weapon_flats=()):
    """Summon gems, ranked by the gain of added flat damage.  Only minions whose
    main skill is an Attack are ranked: added attack damage does not reach spell
    skills.

    Columns: `dmg x` is the minion's damage coefficient from Data/Minions.lua
    (monster damage table value multiplied by it); `addedMult` is PoB's own
    added damage multiplier, `calcLib.mod(..., "AddedPhysicalDamage", "AddedDamage")`,
    which for an Attack minion equals `dmg x` (`CalcActiveSkill.lua:722` makes it
    MORE = (x - 1) * 100) and is 1 for spells.  Both cancel in the gain, which is
    why the ranking is by the monster's base level value, not by the coefficient.

    Gem level 40 makes the minion level `minionLevelTable[40] = 80`, so the flat base
    is `floor(monsterAllyDamageTable[80]) * x` = 1776 * x and every attack minion
    gains `delta / 1776`; only `addedMult != x` breaks that.
    """
    rows = []
    skipped = []
    spells = []
    for entry in results:
        m = entry.get("minion")
        if entry.get("noGem"):
            skipped.append(entry["name"])
            continue
        if not m:
            # Not a minion scan result (an attack skill), not this table's concern.
            continue
        if not m.get("flatBase"):
            skipped.append(entry["name"])
            continue
        if not m.get("isAttack"):
            # A spell minion skill never receives added attack damage.
            spells.append(entry["name"])
            continue
        rows.append({
            "name": entry["name"], "gem": entry.get("gemLevel"),
            "minion_name": m.get("name"), "minion_level": m.get("level"),
            "coeff": m.get("damage"), "flat": m["flatBase"],
            "mult": m.get("addedMult", 1),
            "gain": gain(ARGS.delta, m["flatBase"], m.get("addedMult", 1)),
            "avg": m.get("averageDamage"), "speed": m.get("speed"),
            "attack_time": m.get("attackTime"),
            # A minion that fights with the player's weapon (Manifest Weapon) has the
            # reference weapon as its base, not the monster damage table.
            "weapon": any(abs(m["flatBase"] - f) < 0.5 for f in weapon_flats),
        })
    rows.sort(key=lambda r: r["gain"], reverse=True)
    print(f"MINIONS: ranked by the gain a single +{ARGS.delta:g} flat damage gives per use")
    header = (f"{'#':<3} {'Summon gem':<24} {'Gem':>3} {'Minion':<26} {'Lvl':>4} {'dmg x':>6} "
              f"{'addedMult':>10} {'Flat base':>10} {GAIN_COL:>13} {'Atk spd':>10}")
    print(header)
    print("-" * len(header))
    for rank, row in enumerate(rows[:top], 1):
        mark = "  weapon base" if row["weapon"] else ""
        print(f"{rank:<3} {row['name']:<24} {row['gem']:>3} {str(row['minion_name']):<26} "
              f"{row['minion_level']:>4} {row['coeff']:>6.2f} {row['mult']:>10.2f} {row['flat']:>10.2f} "
              f"{row['gain']:>12.2f}% {fmt_speed(row['speed'], row['attack_time']):>10}{mark}")
    if any(r["weapon"] for r in rows):
        print("\nA `weapon base` minion fights with the equipped reference weapon, so its flat base is the\n"
              "weapon's, not the monster damage table; its percent belongs to the attack table.")
    if spells:
        print(f"\n{len(spells)} summon gems were ignored: their minion's main skill is a spell, so added "
              "attack damage does not reach it: " + ", ".join(spells))
    if skipped:
        print(f"{len(skipped)} minion entries were skipped (no gem, no flat base, or a monster "
              "skill rather than a summon gem): " + ", ".join(skipped))
    print()


def weaponless_table(results, top):
    rows = []
    skipped = []
    for entry in results:
        if entry.get("minion"):
            continue
        if entry.get("noGem"):
            # No skill gem for this skill (default attacks), so it cannot be scanned.
            skipped.append(entry["name"])
            continue
        # Attacks with a weapon base are in the weapon table; only unarmed attacks
        # and attacks with no flat base at all belong here.
        if entry.get("weaponBase") and entry.get("flatBase"):
            continue
        flat = entry.get("flatBase")
        mult = entry.get("addedMult", 1)
        rows.append({
            "name": entry["name"], "gem": entry.get("gemLevel"),
            "flat": flat, "mult": mult,
            "gain": gain(ARGS.delta, flat, mult) if flat else None,
            "avg": entry.get("outAverageDamage") or entry.get("averageDamage"),
        })
    rows.sort(key=lambda r: (r["gain"] is None, -r["gain"] if r["gain"] else 0))
    printable = [r for r in rows if r["flat"]]
    print("Attacks with no weapon (internal base, not comparable to weapon attacks):")
    header = f"{'Skill':<28} {'Gem':>3} {'Flat base':>10} {'Mult':>5} {GAIN_COL:>9} {'Avg dmg/use':>12}"
    print(header)
    print("-" * len(header))
    for row in printable[:top]:
        print(f"{row['name']:<28} {row['gem']:>3} {row['flat']:>10.2f} {row['mult']:>5.2f} "
              f"{row['gain']:>8.2f}% {row['avg'] or 0:>12.2f}")
    n = len(rows) - len(printable)
    if n:
        print(f"\n{n} attack skills have no flat base at all (their damage is not weapon based and PoB "
              "computes no base damage for them), so added flat damage is added to nothing and the gain is 0%:")
        print(", ".join(r["name"] for r in rows if not r["flat"]))
    if skipped:
        print(f"\n{len(skipped)} attack skills have no skill gem (weapon default attacks), they cannot be "
              "put in a socket group and are skipped: " + ", ".join(skipped))
    print()


def main():
    global ARGS, GAIN_COL
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file", help="JSON from skillscan.lua; default is stdin")
    parser.add_argument("--top", type=int, default=10)
    parser.add_argument("--delta", type=float, default=200, help="added flat damage per use")
    parser.add_argument("--attacks", action="store_true")
    parser.add_argument("--minions", action="store_true")
    ARGS = parser.parse_args()
    GAIN_COL = "+%g dmg growth" % ARGS.delta

    text = open(ARGS.file, encoding="utf-8").read() if ARGS.file else sys.stdin.read()
    report = json.loads(text)

    do_attacks = ARGS.attacks or not ARGS.minions
    do_minions = ARGS.minions or not ARGS.attacks
    config = report["config"]
    print(f"character level {report['level']}, added flat damage +{ARGS.delta:g} per use, one use.")
    print(f"weapon spec: base at item level {report['itemLevel']}, Quality {report['quality']}, "
          "prefixes Flaring + Merciless + Dictator's at max roll, Perfect Iron Runes = sockets - 1, "
          "Fishing Rod excluded")
    print(f"config: enemyIsBoss={config['enemyIsBoss']}, enemyLevel used by calcs={config['enemyLevelUsed']}")
    print("Damage growth per use = delta * addedMult / flat base; the skill's own multiplier cancels.  "
          "addedMult is 1 for attacks, spells and Companion-named minions, and equals dmg x for attack minions.")

    entries = report["results"]
    if do_attacks:
        weapon_table(report["weaponsMax"], entries, ARGS.top)
        weaponless_table(entries, 20)
    if do_minions:
        minion_table(entries, ARGS.top, [w["flatAvg"] for w in report.get("weaponsMax", [])])


main()
