# PoB party-support limitations

Findings from scripting the Party tab (see `tools/pob/party*.lua`). These are
PoB behaviours/bugs that make a support character's exported buffs under-count
their real in-game contribution. "Same in the GUI" means the interactive Party
tab has the same issue, because it uses the same export/import path.

Workarounds that live in the agent tooling are marked; anything that would
diverge from PoB's own numbers is opt-in behind a flag.

## 1. `PerStat ... actor=parent` mods resolve to 0 (Blackened Heart)

A mod that scales with one of the **support's** stats, e.g. Blackened Heart
(`Tree:2877`): "4% increased Magnitude of Unholy Might Buffs you grant per 100
maximum Mana" → `Multiplier:UnholyMightMagnitude BASE 4 { type=PerStat,
stat=Mana, div=100, actor=parent }`.

Through the Party-tab text import the "parent" actor link is never established,
so `PerStat actor=parent` reads 0 and the mod contributes nothing. Unholy Might
itself (`Tree:26085`) still works off the base magnitude 100
(`CalcPerform.lua:661-662`), so the keystone shows ~+25% but Blackened Heart adds
nothing on top.

Evidence (Lich, support Mana 9964): with a flat magnitude of `4 * 9964/100 ≈ 399`
the Unholy Might contribution goes from +24.9% to +124.1% DPS.

Workaround: `--fix-parent-stats` flattens these mods to
`value * supportStat / div` using the support's exported stats.

## 2. Party curses share the target's curse slots

All ally curses are dropped into the target's curse-slot pool and limited by the
target's `output.EnemyCurseLimit` (`CalcPerform.lua:3002-3068`); the target's own
curses are processed first. A build with 1 curse slot (used by its own Despair)
gets ~0 from a support's curses.

Workaround: max-support mode raises `EnemyCurseLimit` so the support's curses land.
Note: a curse whose name duplicates one of the target's own curses is still skipped
(ally curses get `priority = 0` and never replace by effect). `--replace-curses`
disables the target's duplicate curse gem so the support's version takes the slot.

## 3. `Condition:Party:` prefix mismatch drops conditional enemy mods (Malice, Chill)

`EnemyConditions` are imported as `Condition:Party:<name>`
(`PartyTab.lua:ParseBuffs` does `gsub("Condition:", "Condition:Party:")`), but the
matching `EnemyMods` entries test the bare `Condition:<name>`. The condition never
matches, so the mod is not applied.

Confirmed with Malice (`Tree`/`SkillGemMalice`): it is exported as
`EnemyMods SelfCritChance ... type=Condition/var=ApplyCriticalWeakness` plus
`EnemyConditions Condition:ApplyCriticalWeakness`, yet after import
`enemyDB:Sum("BASE", nil, "SelfCritChance") == 0` — Malice contributes nothing.
Chill is unaffected only because it also has an unconditional `-30% ActionSpeed`
entry.

Workaround: `--fix-party-conditions` also adds the bare `Condition:<name>` to the
enemy mod list on import, so the conditional mods resolve (Malice then shows its
real value, e.g. +7.5% DPS on the Fireball test build). Same in the GUI by default.

## 4. Wither only affects chaos damage taken

Wither is exported as an `EnemyMods` multiplier
(`ChaosDamageTaken ... type=Multiplier/var=WitheredStack, limit=10`), so it only
raises **chaos** damage the enemy takes, and only when `WitheredStack` > 0
(max-support forces 10). It is not a curse slot, so it always applies.

## 5. Banners are gated behind `Condition:BannerPlanted`

Banner auras (Defiance / War / Dread) carry `type=Condition/var=BannerPlanted`.
Without that config flag they do nothing. Max-support sets `bannerPlanted = true`.

## 6. Attack-only supports do nothing for spell builds

War Banner grants Attack damage; on a spell build (Fireball) it is 0. Expected, not
a bug — listed so a 0 in the breakdown is not mistaken for a failure.

## 7. "Watch How I Do It" (Tactician) not counted on allies/minions

`Tree:16249`: "Allies in your Presence gain added Attack Damage equal to 25% of your
main hand Weapon's damage". PoB exports it only as the player-only
`GainMainHandDmgFromParent` flag (`ModParser.lua:3302` also emits
`Multiplier:MainHandDamageToAllies BASE 25`), and the parent's weapon damage is not
in the target's calc, so it evaluated to 0 everywhere.

Workaround: `--fix-ally-weapon-buffs` bakes the flat value — 25% of the support's
main-hand PhysicalMin/Max (e.g. 221–405 for the Tactician's Ironwood Greathammer) —
as `PhysicalMin`/`PhysicalMax BASE` with `ModFlag.Attack` in the extraAura (same
shape as Kraken Blow's FireMin/Max). `ModFlag.Attack` keeps it to attacks, so
spellcasters (Fireball, Skeletal Mages) get nothing. The extraAura is applied to
`env.minion.modDB` too (`CalcPerform.lua:3239`), so attack minions (Sniper,
Warrior, Brute, Reaver) benefit. On the KeRaN Ice Shot build this takes the
Tactician from +666% to +941% DPS. (Note: `createMod`'s 4th vararg is *source*,
then flags, then keywordFlags — pass `nil, ModFlag.Attack, 0`; and 65536 is
`ModFlag.Axe`, not Attack.)