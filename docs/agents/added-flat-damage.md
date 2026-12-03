# Ranking skills by the gain from a fixed added flat damage

Question: at character level 40, which Attack skills and which summon (Minion)
gems gain the most from a fixed amount of added flat damage, say `Δ = 200` per
use.

## The maths, from PoB itself

`src/Modules/CalcOffence.lua:4131-4136` computes the base damage of a hit:

```lua
local baseMultiplier = activeSkill.activeEffect.grantedEffectLevel.baseMultiplier or skillData.baseMultiplier or 1
local addedMin = skillModList:Sum("BASE", cfg, damageTypeMin) + enemyDB:Sum("BASE", cfg, "Self"..damageTypeMin)
local addedMult = calcLib.mod(skillModList, cfg, "Added"..damageType.."Damage", "AddedDamage")
local baseMin = ((source[damageTypeMin] or 0) + (source[damageType.."BonusMin"] or 0) + (addedMin * addedMult)) * baseMultiplier
```

`source` is the weapon data for the player, and the monster damage table for a
minion (`CalcActiveSkill.lua:984-1016`). So the relative gain of adding `Δ` flat
is

```
gain = Δ * addedMult / flatBase
```

(the growth of the flat base; the skill's own percentage multiplier — `baseMultiplier`
and every `Increased Damage` mod — cancels out of the ratio, so the ranking is a
property of the flat base, not of the skill).

Two numbers decide `addedMult`:

* **Attacks**: `addedMult = 1`. There is no producer of `AddedDamage` in the
  current data (`src/Data/ModCache.lua` has none), so added flat damage is added
  as-is.
* **Minions**: `CalcActiveSkill.lua:722` creates
  `AddedDamage MORE = (minionData.damage - 1) * 100`, so `addedMult` equals the
  minion's damage coefficient from `src/Data/Minions.lua`. A Raised Zombie
  (0.75) receives 75 % of the added flat damage, a Wild Bear Spirit (4.5)
  receives 450 % of it. The coefficient multiplies the base as well
  (`weaponData` = `floor(allyDamageTable[level]) * damage`), so it cancels in the
  ratio: for two minions of the same level the gain is the same.

Levels used by the scan: the reference weapon is the **strongest** base of each
weapon type at item level 82 (Fishing Rod excluded), and summon gems are taken at
**gem level 40**, which makes the minion level `minionLevelTable[40] = 80`
(`CalcActiveSkill.lua:972` picks the minion level, `:1171-1178` picks the minion
skill level as the highest with `levelRequirement <= minion.level`, i.e. 40).
At character level 40 a gem is capped by its `levelRequirement`, which gives gem
level 10 and minion level 20 (`ProcessGemLevel`, `SkillsTab.lua:1279-1292`); that is
not what is measured here.

Spell-based minion skills are excluded: `AddedDamage` and the Tactician mod are
gated by `SkillType.Attack`, so added flat damage does not reach a spell
(Kelari, Kelari's Malediction).  `minion.isAttack` is read from
`minionSkill.skillTypes[SkillType.Attack]`.

Consequences:

* **Attacks cannot be ranked against each other.** Every attack skill that can
  wield the same weapon base has the same flat base, so the answer is the weapon
  with the lowest damage.
* **Minions at the same level are almost tied.** With gem level 40 every summon gem
  gives minion level 80, so `floor(allyDamageTable[80]) = 1776` is the same for all of
  them: gain ≈ `Δ / 1776` = 11.26 %. Only rounding (`floor` of min/max around
  `damageSpread`) and the `addedMult` exceptions differ.
* Spell-based minion skills get **nothing**: the `AddedDamage MORE` mod is
  Attack-flagged, so it does not apply to them (Kelari, Artillery Squad's
  `Death From Above`).
* Skills with no flat base at all (`baseDealsNoDamage`, heralds, palms, shields,
  concoction triggers) get nothing: gain 0 %.

## The reference weapon

PoB computes the weapon damage in `Classes/Item.lua:2516-2525`:

```lua
min = round((baseMin + localAddedMin) * (1 + localPhysicalInc / 100) * (1 + quality / 100))
```

so the flat base of a reference weapon is `(base + Flaring adds) × increased × quality`,
where `increased` = Merciless 179 % + Dictator's 79 % + `socketLimit - 1` Perfect Iron
Runes (20 % each, `Data/ModRunes.lua:3709`). Three things PoB requires and my first
version missed:

* **The `Sockets:` line is mandatory for runes.** `Item.lua:2181` applies runes by socket
  index (`for i = 1, self.itemSocketCount do local name = self.runes[i]`), so without the
  line the weapon has no sockets and every `Rune:` line is ignored; with it, a rune beyond
  `socketLimit` is ignored as well, so PoB never models the exceptional base: the count
  that is applied is `min(number of `Rune:` lines, socketLimit)`, here `socketLimit - 1`.
* **Flaring has two ranges**: `LocalAddedPhysicalDamage9` = Adds (26-39) to (44-66) for
  one hand weapons and bows, `LocalAddedPhysicalDamageTwoHand9` = Adds (37-55) to (63-94)
  for two hand weapon bases (`ModItem.lua:507`, `:516`). PoB chooses by the first
  weightKey the base tag matches (`Item.lua:1841`), so a Bow, which carries both the `bow`
  and the `two_hand_weapon` tag, takes the one hand range; Crossbow, Talisman and the
  two hand bases take 55-94 at maximum roll.
* Item level does not scale weapon damage; it only gates which bases and runes are
  available (`levelReq = 50` for Perfect Iron Rune, `level = 75/82` for the prefixes).

Verification against a real item (`tools/pob/itemcheck.lua`): PoB parses the ilvl 82
Ironwood Greathammer below to exactly `Physical Damage: 883-1621` (avg 1252), with base
105-196, Quality 30, `179% + 79% + 72% (rune)`, `Adds 53 to 94`. The reference version
of the same base in the spec (adds 55-94, three Perfect Iron Runes = 60 %) is
`869-1576`, avg 1222.5: `(105 + 55) × 4.18 × 1.3 = 869`, `(196 + 94) × 4.18 × 1.3 = 1576`.

## "Watch How I Do It" (Tactician, tree node 16249)

"Allies in your Presence gain added Attack Damage equal to 25 % of your main hand
Weapon's damage". PoB parses it (`ModParser.lua:3302-3305`) into
`ExtraAura{onlyAllies, flag("GainMainHandDmgFromParent")}` and
`Multiplier:MainHandDamageToAllies = 25`; `CalcOffence.lua:820-833` turns it into
`PercentStat` mods on the minion's Attack skills.

Measured with `--probe`: reference one hand mace flat 466-776, so the mod contributes
`ceil(466 × 0.25) = 117` to `ceil(776 × 0.25) = 194` (PoB rounds each end up, avg 155.5)
to the minion's added damage sums. In the minion's base it lands as `avg 155.5 × x`:
Raised Zombie (0.75) +116.6, Wild Bear Spirit (4.5) +699.8, i.e. **scaled by the
minion's damage coefficient, not added in full**; Cackling Companion, whose name matches
"Companion", gets the whole 155.5. Kelari and Artillery Squad (`Death From Above` is a
spell) get nothing, because the mod is gated by `SkillType.Attack`.

Two traps found while verifying this:

* Equipping one item in both Weapon 1 and Weapon 2 makes PoB read the weapon's
  mods twice (`Multiplier:MainHandDamageToAllies` became 50 instead of 25). The
  scan equips the main hand only.
* `data.gemForSkill` is keyed by the granted effect table, not by skill id
  (`Data.lua:983`), and default attacks (`Mace Strike`, `Bow Shot`, ... with the
  `Melee*Player` ids) have no gem, so they cannot be put in a socket group.

## Columns of the tables

* `dmg x` — the minion's damage coefficient, `Minions.lua` `damage`, multiplied on
  `floor(monsterAllyDamageTable[minionLevel])` (`CalcActiveSkill.lua:986`).
* `addedMult` — PoB's own added damage multiplier,
  `calcLib.mod(skillModList, skillCfg, "AddedPhysicalDamage", "AddedDamage")`
  (`CalcOffence.lua:4134`).  For an Attack minion it equals `dmg x`; for spells it is
  1; and it is 1 for minions whose name matches "Companion", because the coefficient
  mod carries `SkillName{ "Spectre", "Companion" }, partialMatch, summonSkill, neg`
  (`CalcActiveSkill.lua:723`) and is excluded for them.  Cackling Companions is the
  case: its added damage is applied in full.
* Both cancel in the gain, so the ranking is by `monsterAllyDamageTable[80] = 1776.43`
  (every attack minion ≈ `200 / 1776` = 11.26 %), and the exceptions are exactly the
  minions whose `addedMult` is not their coefficient: Cackling Companions (name matches
  "Companion", gain `200 / (1776 × 0.77)` = 14.63 %).
* **Manifest Weapon** is excluded (`EXCLUDED_SKILLS`): the gem is not in the game yet.
  It is also the one summon whose minion fights with the player's weapon, so its flat
  base would have been the reference weapon's (1222.5 on Ironwood Greathammer), not the
  monster damage table; `skillrank.py` marks such rows `weapon base`.

## Skills with their own base (concoctions, surges)

`--at=<skillId>[:<gemLevel>][:<weaponType>]` scans one skill at a pinned gem level,
`--addflat=N` equips a ring with a global `Adds N to N Physical Damage` line:

```bash
tools/pob/pob.sh tools/pob/skillscan.lua --at=ExplosiveConcoctionPlayer:10 --addflat=313 --indent
```

* The concoction gems have `naturalMaxLevel = 20`, and level 11 needs character
  level 41, so at character level 40 the highest usable level is **10**
  (`levelRequirement = 36`) — the same `ProcessGemLevel` rule as every attack gem.
  Level 40 does not exist for them.
* Added flat damage **does** reach them: they are `SkillType.Attack`, and
  `addedMin` is a BASE sum over the skill's own cfg (`CalcOffence.lua:4133`).
  Measured with the ring: Explosive Concoction `143.31 → 362.34` average damage.
* A weapon's **local** `Adds ...` line does not: `weaponTypes = { ["None"] = true }`,
  so with a Dagger equipped the base stays `3.5`.
* Their base is scaled by the stat set's effectiveness (`baseEffectiveness = 4.5`,
  `incrementalEffectiveness = 0.2735`, interpolated by actor level in
  `CalcTools.lua:189-194`) while the added flat is not, so `Δ / flatBase` is **not**
  the gain of average damage for them: the measured gain runs from `+152.8 %`
  (Explosive, level 10) to `+32006 %` (Conductive Runes) for the same `Δ / 3.5`.
  The `Δ / flatBase` ranking is only valid where the base is not effectiveness
  scaled, i.e. weapon attacks.
* Verified exact on a skill without `baseEffectiveness` (Conductive Runes): with
  `--enemyarmour=0` the average damage scales linearly, `2.112 → 191.02` = `316.5 / 3.5`,
  so the base gain really is `+8942.86 %`; with the default armour the same skill
  measures `+32006 %`, i.e. the gap is enemy armour mitigation, not the formula.
* The three flask concoctions (Explosive `baseEffectiveness 4.5`, Fulminating `4.2`,
  Shattering `3.9`) do scale their base, so their real denominator is the
  effectiveness-scaled base (Explosive ≈ `113.5`, not `3.5`) and their real gain is
  ≈ `+164 %`, not `+8943 %`. Acidic (`2.3`) and Bleeding (`4.2`) interpolate
  linearly, so their `Δ / flatBase` (`+317.8 %`, `+176.3 %`) matches the measurement.

## Dual wielding the same one hand weapon

An attack that can be used with both hands gets **two calc passes**, one per hand:
`CalcOffence.lua:2521-2580` builds a pass with `source = actor.weaponData1` and
`cfg = weapon1Cfg` (condition `MainHandAttack`), and one with `weaponData2` /
`weapon2Cfg` (condition `OffHandAttack`); `CalcActiveSkill.lua:527-569` decides
whether a hand is used from the skill's weapon types. The added flat damage is
applied inside each pass (`CalcOffence.lua:4135` uses that pass's `source`), so
**each hand receives the whole `Δ`** — the modifier is not split between the hands.

The hands are then combined by `combineStat` (`CalcOffence.lua:2600-2686`):

| Skill data | Average damage | Attack speed |
| --- | --- | --- |
| default (alternating) | `(main + off) / 2` | `2 / (1/main + 1/off)` (harmonic mean) |
| `doubleHitsWhenDualWielding` | `(main + off) / 2` | `2 / (1/main + 1/off)` |
| `combinesHitsWhenDualWielding` | `main + off` | `1 / (1/main + 1/off)` |

So for two identical weapons with flat base `F` and added flat `Δ`:

* alternating / double hit: base `F → F + Δ`, gain `Δ / F`;
* combined hit: base `2F → 2F + 2Δ`, gain `Δ / F`.

The gain is the same as for one weapon; dual wielding changes the damage per use
(and the speed), not the relative gain. Measured with
`--dual=<skillId>:<weaponType>` (default Dagger): Lightning Spear on Grand Spear,
`F = 634`, `Δ = 200` → `+31.55 %` per hand and for the pair, `AverageDamage`
470.6 → 892.6 one handed and 1253.7 → 1675.7 with both hands, speed 0.84 unchanged.

A skill that only accepts a main hand weapon (`MainHandOnly`, `forceMainHand`,
`DualWieldRequiresDifferentTypes`, `Spectral Shield Throw`) never gets the second
pass, so the off hand contributes nothing.

## Checking one gem against its in-game tooltip

`--gem=N` scans a single summon gem (Skeletal Sniper) at that gem level and prints
PoB's own numbers:

```bash
tools/pob/pob.sh tools/pob/skillscan.lua --gem=18 --indent
```

PoB at gem level 18: minion level `minionLevelTable[18] = 36`, monster base
`floor(monsterAllyDamageTable[36]) = 158`, `damage` = 1.15, so the flat base is
`158 × 1.15 = 181.7` (PoB rounds it to 127–236, avg 181.5); the Basic Attack
(`MinionMeleeBow`, level 1, `baseMultiplier` 1) hits for that range. For a tooltip
comparison the minion is level 36, not 18 and not 80.

## Running it

```bash
tools/pob/pob.sh tools/pob/skillscan.lua --all | python tools/pob/skillrank.py --top 10 --delta 200
tools/pob/pob.sh tools/pob/skillscan.lua --probe --indent     # reference weapons + Tactician check
tools/pob/pob.sh tools/pob/skillscan.lua --gem=18 --indent    # one summon gem at gem level 18
tools/pob/pob.sh tools/pob/skillscan.lua --dual=LightningSpearPlayer:Spear --delta=200 --indent
tools/pob/pob.sh tools/pob/skillscan.lua --at=ExplosiveConcoctionPlayer:10 --addflat=313 --indent
```

`skillscan.lua` boots PoB headless once, builds the reference weapon per weapon
type from `data.itemBases` (Quality 30, Flaring + Merciless + Dictator's at
maximum roll, Perfect Iron Runes = `socketLimit - 1`, Fishing Rod excluded), equips
it, puts one gem in a socket group (attack gems at the highest level a level 40
character can use, summon gems at level 40), runs a calc pass and reads
`PhysicalMinBase`/`PhysicalMaxBase`, `Speed`, `baseMultiplier`, `addedMult`,
`minion.isAttack`. The whole 197-skill scan takes ~6 s.
