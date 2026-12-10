-- Checks that PoB reproduces a real ilvl 82 weapon from its raw text, and shows which
-- lines of the reference weapon PoB actually applies.
--
-- PoB's weapon damage (Item.lua:2655-2664):
--   min = round((baseMin + localAddedMin) * (1 + localPhysicalInc / 100) * (1 + quality / 100))
-- so the flat base is (base + adds) * increased * quality, and the item level only
-- gates which bases and runes are available.

local dkjson = require "dkjson"
local t_insert = table.insert

newBuild()
runCallback("OnFrame")

local data = build.data
local BASE = "Ironwood Greathammer"
-- itemBases keys are metadata ids since upstream #2652; resolve by display name.
local base = assert(data.getItemBase(BASE))

local ITEM = [[
Rarity: Rare
Pain Breaker
Ironwood Greathammer
--------
Quality: +30% (augmented)
Physical Damage: 883-1621 (augmented)
Critical Hit Chance: 5.00%
Attacks per Second: 1.00
--------
Requires: Level 77, 105 Str
--------
Sockets: S S S S
--------
Item Level: 82
--------
72% increased Physical Damage (rune)
Bonded: 80% increased effect of Fully Broken Armour (rune)
--------
Causes 47% increased Stun Buildup (implicit)
--------
179% increased Physical Damage (fractured)
79% increased Physical Damage
Adds 53 to 94 Physical Damage
+195 to Accuracy Rating
35% reduced Attribute Requirements
Gain 37 Mana per enemy killed
+31 to Strength (desecrated)
--------
Corrupted
]]

local function flat(it)
	local w = it.weaponData[1]
	return { ilvl = it.ilvl, quality = it.quality, sockets = #it.sockets, runes = #it.runes,
		physMin = w.PhysicalMin, physMax = w.PhysicalMax,
		avg = (w.PhysicalMin + w.PhysicalMax) / 2, attackRate = w.AttackRate }
end

local report = {
	base = { name = BASE, physMin = base.weapon.PhysicalMin, physMax = base.weapon.PhysicalMax,
		avg = (base.weapon.PhysicalMin + base.weapon.PhysicalMax) / 2,
		reqLevel = base.req and base.req.level, socketLimit = base.socketLimit },
	realItem = flat(new("Item"):Item(ITEM)),
}

local PREFIX = { "Adds 39 to 66 Physical Damage", "179% increased Physical Damage",
	"79% increased Physical Damage", "+200 to Accuracy Rating" }

local function make(opt)
	local lines = { BASE, "Quality: 30" }
	for _, line in ipairs(PREFIX) do t_insert(lines, line) end
	if opt.sockets then
		local sock = { }
		for _ = 1, base.socketLimit do t_insert(sock, "S") end
		t_insert(lines, "Sockets: " .. table.concat(sock, " "))
		for _ = 1, (opt.runes or base.socketLimit) do t_insert(lines, "Rune: Perfect Iron Rune") end
	end
	if opt.ilvl then t_insert(lines, "Item Level: " .. opt.ilvl) end
	return flat(new("Item"):Item(table.concat(lines, "\n")))
end

report.specNoSockets = make({})
report.specSocketsNoRunes = make({ sockets = true, runes = 0 })
report.specSocketsRunes = make({ sockets = true, runes = base.socketLimit })
report.specRunesPlusOne = make({ sockets = true, runes = base.socketLimit + 1 })

-- The highest physical damage rune PoB has for a weapon socket.
local bestRune
for name, runeData in pairs(data.itemMods.Runes) do
	local slot = runeData["weapon"]
	if slot and slot.type == "Rune" then
		for _, line in ipairs(slot) do
			local num = line:match("^(%d+)%% increased Physical Damage$")
			if num and (not bestRune or tonumber(num) > bestRune.value) then
				bestRune = { name = name, value = tonumber(num), levelReq = slot.levelReq }
			end
		end
	end
end
report.bestPhysicalRune = bestRune

io.write(dkjson.encode(report, { indent = "  " }) .. "\n")
