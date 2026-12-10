-- Path of Building headless skill scan.
--
-- Ranks skills by the flat damage base that an added flat damage modifier is
-- measured against.  Because `baseMin = (weaponFlat + added * addedMult) *
-- baseMultiplier` (CalcOffence.lua:4135), the skill's percentage multiplier
-- cancels out of the relative gain, so the ranking is a property of the flat
-- base, not of the final damage.  PoB computes every number; this script only
-- reads outputs and divides by `baseMultiplier`.
--
-- Usage (from the repository's `src/` directory):
--
--   luajit ../tools/pob/boot.lua ../tools/pob/skillscan.lua --probe
--   luajit ../tools/pob/boot.lua ../tools/pob/skillscan.lua --all --indent
--
-- Reference weapon, per weapon type: the base of that type with the highest
-- average base damage at item level 82, with Quality 30, the three T1 local
-- physical prefixes at maximum roll (Flaring, Merciless, Dictator's) and
-- `socketLimit - 1` Perfect Iron Runes.  Fishing Rod is not a weapon here.
--
-- Extra modes: `--gem=N` scans the Skeletal Sniper summon gem at gem level N,
-- `--dual=<skillId>[:<weaponType>]` scans one attack skill with the same reference
-- weapon in both hands, `--delta=N` overrides the added flat damage.
--
-- Prints one JSON document on stdout; PoB's diagnostics go to stderr.

local dkjson = require "dkjson"

local CHAR_LEVEL = 40
local ITEM_LEVEL = 82
local QUALITY = 30
local DELTA = 200
-- Summon gems at level 40 make the minion level `minionLevelTable[40]` = 80.
local MINION_GEM_LEVEL = 40
-- The number of Perfect Iron Runes on the reference weapon: 2 fewer than the
-- socket limit PoB was applying (the scan previously wrote `socketLimit + 1` lines
-- and PoB applied `socketLimit` of them), so `socketLimit - 1`.
local RUNE_COUNT_OFFSET = -1
local m_max = math.max
-- Weapon types excluded from the reference weapon set.
local EXCLUDED_TYPES = { ["Fishing Rod"] = true }
-- Summon gems that are not in the game yet, so they are not ranked.
local EXCLUDED_SKILLS = { ["ManifestWeaponPlayer"] = true }

-- T1 local physical prefixes at maximum roll, as literal mod lines.
-- Flaring has two ranges: `LocalAddedPhysicalDamage9` (one hand and bows) and
-- `LocalAddedPhysicalDamageTwoHand9` (two hand weapon bases).  PoB picks the
-- first weightKey the base tag matches (`Item.lua:1841`), so a bow, which has
-- both the `bow` and the `two_hand_weapon` tag, takes the one hand range.
local PREFIX_ADDS_ONE_HAND = "Adds 39 to 66 Physical Damage"
local PREFIX_ADDS_TWO_HAND = "Adds 55 to 94 Physical Damage"
local PREFIX_PERCENT = {
	"179% increased Physical Damage",      -- Merciless: (170-179)%, ModItem.lua:620
	"79% increased Physical Damage",       -- Dictator's: (75-79)%, ModItem.lua:628
	"+200 to Accuracy Rating",            -- the accuracy half of Dictator's
}

local function parseArgs(argv)
	local opts = { probe = false, all = false, minions = false, attacks = false, indent = false, gem = nil, delta = nil, dual = nil, at = nil, spectres = {} }
	for _, a in ipairs(argv) do
		if a == "--probe" then opts.probe = true
		elseif a == "--all" then opts.all = true
		elseif a == "--minions" then opts.minions = true
		elseif a == "--attacks" then opts.attacks = true
		elseif a == "--indent" then opts.indent = true
		elseif a:sub(1, 6) == "--gem=" then opts.gem = tonumber(a:sub(7))
		elseif a:sub(1, 8) == "--delta=" then opts.delta = tonumber(a:sub(9))
		elseif a:sub(1, 7) == "--dual=" then opts.dual = a:sub(8)
		elseif a:sub(1, 5) == "--at=" then opts.at = a:sub(6)
		elseif a:sub(1, 10) == "--addflat=" then opts.addflat = tonumber(a:sub(11))
		elseif a:sub(1, 14) == "--enemyarmour=" then opts.enemyarmour = tonumber(a:sub(15))
		elseif a:sub(1, 10) == "--spectre=" then opts.spectres[#opts.spectres + 1] = a:sub(11)
		end
	end
	if not (opts.probe or opts.all or opts.minions or opts.attacks or opts.dual or opts.gem or opts.at or #opts.spectres > 0) then
		opts.all = true
	end
	return opts
end

local opts = parseArgs({ ... })

newBuild()
build.characterLevel = CHAR_LEVEL
-- Config is left at defaults except the boss preset: Pinnacle is the shipped
-- default and drags enemy level to 82, which distorts hit chance.  With
-- enemyIsBoss = None the enemy level follows the character level (40).
build.configTab.input.enemyIsBoss = "None"
-- PoB ships enemyLevel = 82 with the boss preset; the config tab rebuilds its
-- resolved level from the input table on every frame, so put the level in the
-- input (a direct `configTab.enemyLevel` assignment is wiped by UpdateLevel).
build.configTab.input.enemyLevel = CHAR_LEVEL
-- `--enemyarmour=N` pins the enemy's base armour, to check how much of the
-- difference between the base gain and the average damage gain is mitigation.
if opts.enemyarmour then
	build.configTab.input.enemyArmour = opts.enemyarmour
end
runCallback("OnFrame")

-- `--addflat=N` equips a ring with a global, Attack-flagged "Adds N to N Physical
-- Damage" line, i.e. the same BASE PhysicalMin/Max mods a real ring or amulet
-- produces.  A weapon's own local `Adds ...` line is baked into its weapon data
-- instead (Item.lua:2655-2664) and only reaches a skill that uses that weapon.
if opts.addflat then
	local ring = new("Item"):Item(table.concat({
		"Rarity: Rare", "Agent Flat Ring", "Lazuli Ring", "--------",
		"Adds " .. opts.addflat .. " to " .. opts.addflat .. " Physical Damage",
		"--------", "Item Level: " .. ITEM_LEVEL,
	}, "\n"))
	build.itemsTab:AddItem(ring, true)
	build.itemsTab.slots["Ring 1"]:SetSelItemId(ring.id)
	build.buildFlag = true
	runCallback("OnFrame")
end

local data = build.data
local monsterAllyDamageTable = data.monsterAllyDamageTable
local t_insert = table.insert
local m_min = math.min

-- The highest (`mode = "max"`) or lowest (`mode = "min"`) base of a weapon type
-- that is usable at item level 82.  Quality, prefixes and runes scale every
-- base of a type in the same way, so the ordering by base average damage is the
-- ordering by the flat base the added damage is measured against.
local function bestBase(weaponType, mode)
	local best
	for name, base in pairs(data.itemBases) do
		-- Runemastered/Runeforged variants already bake in quality and rune
		-- bonuses, and hidden bases are not sellable bases, so only plain bases
		-- are candidates; the spec adds quality and runes on top of them.
		if base.weapon and base.type == weaponType and base.weapon.PhysicalMin and base.weapon.PhysicalMax
			and not EXCLUDED_TYPES[weaponType]
			and not base.hidden and not name:find("^Runemastered ") and not name:find("^Runeforged ") then
			local reqLevel = base.req and base.req.level or 0
			if reqLevel <= ITEM_LEVEL then
				local avg = (base.weapon.PhysicalMin + base.weapon.PhysicalMax) / 2
				local better = (not best) or (mode == "min" and avg < best.avg)
					or (mode ~= "min" and avg > best.avg)
				if better then
					best = {
						-- itemBases keys are metadata ids since upstream #2652 (same-name
						-- bases); the display name is base.name, the key is base.id.
						name = base.name, id = base.id or name, type = weaponType, avg = avg,
						physMin = base.weapon.PhysicalMin, physMax = base.weapon.PhysicalMax,
						attackRate = base.weapon.AttackRateBase, sockets = base.socketLimit or 0,
						reqLevel = reqLevel,
						-- The Flaring range of the base: two hand bases use the two hand
						-- range, bows take the one hand range (their `bow` tag matches
						-- first).
						twoHandAdds = base.tags and base.tags.two_hand_weapon and not base.tags.bow,
					}
				end
			end
		end
	end
	return best
end

-- Build the reference weapon as a raw item and add it to the build.
-- PoB computes the weapon damage as
--   min = round((baseMin + localAddedMin) * (1 + localPhysicalInc / 100) * (1 + quality / 100))
-- (Item.lua:2655-2664), so quality, the T1 prefixes and the runes are all part of
-- the flat base.  Runes need the `Sockets:` line to be applied (`Item.lua:2316`
-- applies `self.runes[i]` for `i = 1, itemSocketCount`), so a rune beyond the socket
-- count is ignored and the count used here is `socketLimit - 2`.
local function makeWeapon(base, extraLines)
	local lines = { base.name, "Quality: " .. QUALITY }
	for _, line in ipairs(extraLines or { }) do t_insert(lines, line) end
	-- The perfect roll of the Flaring prefix that this base can roll.
	t_insert(lines, base.twoHandAdds and PREFIX_ADDS_TWO_HAND or PREFIX_ADDS_ONE_HAND)
	for _, line in ipairs(PREFIX_PERCENT) do t_insert(lines, line) end
	local sockets = { }
	for _ = 1, base.sockets do t_insert(sockets, "S") end
	t_insert(lines, "Sockets: " .. table.concat(sockets, " "))
	for _ = 1, m_max(base.sockets + RUNE_COUNT_OFFSET, 0) do t_insert(lines, "Rune: Perfect Iron Rune") end
	t_insert(lines, "Item Level: " .. ITEM_LEVEL)
	local raw = table.concat(lines, "\n")
	local item = new("Item"):Item(raw)
	-- Same-name bases (#2652): the display name alone can resolve to the wrong
	-- base, so re-parse forced to this base id (upstream's own copy pattern,
	-- Item.lua:1940). Without it item.base/weaponData can come out empty.
	if base.id then
		item:ParseRaw(raw, nil, nil, base.id)
	end
	build.itemsTab:AddItem(item, true)
	return item
end

-- Equip the reference weapon in the main hand only, or empty the weapon slots
-- for an unarmed skill: a weapon left over from the previous scan would become
-- that skill's base.  The off hand is deliberately left empty by default: PoB
-- reads an item equipped in both slots twice, which doubles any mod the weapon
-- carries.  `dual` equips the same reference weapon in both hands, which is how
-- a dual wielding attack gets its damage.
local function equipWeapon(item, dual)
	build.itemsTab.slots["Weapon 1"]:SetSelItemId(item and item.id or 0)
	build.itemsTab.slots["Weapon 2"]:SetSelItemId(dual and item and item.id or 0)
	build.buildFlag = true
end

-- Highest gem level a level-40 character can use, the rule SkillsTab:ProcessGemLevel uses.
local function gemLevelFor(skillId)
	local grantedEffect = data.skills[skillId]
	if not grantedEffect or not grantedEffect.levels then return nil end
	local best
	for level, levelData in pairs(grantedEffect.levels) do
		if (levelData.levelRequirement or 0) <= CHAR_LEVEL and (not best or level > best) then
			best = level
		end
	end
	return best
end

-- Replace the socket group list with one group holding this gem.
-- The first calc pass inserts the weapon's Default Attack group, so the gem's
-- own group index is only known after that pass; the second pass makes it the
-- main skill.
local function setMainSkill(skillId, level)
	build.skillsTab.socketGroupList = { }
	-- A group with no `source` is a plain skill gem group: CalcSetup.lua:2083 only
	-- removes groups that have a source (item, tree, default attack) which is not
	-- currently granted, so the source-less group survives the recalc.
	local group = { label = "", enabled = true, gemList = { } }
	group.gemList[1] = {
		gemId = data.gemForSkill[data.skills[skillId]], skillId = skillId,
		nameSpec = data.skills[skillId].name, level = level, quality = 0,
		enabled = true, count = 1, corrupted = false, corruptLevel = 0,
		enableGlobal1 = true, enableGlobal2 = true,
	}
	t_insert(build.skillsTab.socketGroupList, group)
	build.skillsTab:ProcessSocketGroup(group)
	build.mainSocketGroup = 1
	build.modFlag = true
	build.buildFlag = true
	runCallback("OnFrame")

	for index, socketGroup in ipairs(build.skillsTab.socketGroupList) do
		local gem = socketGroup.gemList[1]
		if gem and gem.skillId == skillId and socketGroup.source ~= "Default Attack" then
			if build.mainSocketGroup ~= index then
				build.mainSocketGroup = index
				build.modFlag = true
				build.buildFlag = true
				runCallback("OnFrame")
			end
			return
		end
	end
end

local function section(table, key)
	local row = table and table[key]
	return row
end

-- baseMultiplier is read exactly the way CalcOffence reads it.
local function baseMultiplierOf(mainSkill)
	local levelData = mainSkill.activeEffect.grantedEffectLevel
	local bm = levelData and levelData.baseMultiplier
	if not bm then bm = mainSkill.skillData.baseMultiplier end
	return bm or 1
end

-- The flat base an added flat damage modifier is added to, before the skill's
-- percentage multiplier: PoB stores the post-multiplier value in PhysicalMinBase.
local function flatBaseOf(row, bm)
	if not row then return nil end
	local minBase, maxBase = row.PhysicalMinBase, row.PhysicalMaxBase
	if not minBase and not maxBase then return nil end
	return ((minBase or 0) + (maxBase or 0)) / 2 / bm
end

-- `base` is the reference weapon base to equip (nil = unarmed, no weapon);
-- `extraLines` are extra mod lines for it, used by the Tactician check.
-- `levelOverride` pins the gem level (nil = the default for the skill kind).
-- `dual` equips the same weapon in both hands.
local function scan(skillId, base, extraLines, levelOverride, dual)
	local grantedEffect = data.skills[skillId]
	local level = gemLevelFor(skillId)
	if not level then return nil end
	-- Only skill gems can be put in a socket group; the default attacks
	-- (MeleeMaceMacePlayer and similar) have no gem and cannot be scanned.
	-- data.gemForSkill is keyed by the granted effect table, not by skill id.
	local gemId = data.gemForSkill[grantedEffect]
	if not gemId then
		return { id = skillId, name = grantedEffect.name, gemLevel = level, noGem = true }
	end
	-- Summon gems are taken at gem level 40, which makes the minion level
	-- `minionLevelTable[40] = 80` (`CalcActiveSkill.lua:972`).  The minion's own skill
	-- level is then the highest with `levelRequirement <= 80` (`:1171-1178`).
	if grantedEffect.minionList then
		level = m_min(MINION_GEM_LEVEL, #grantedEffect.levels)
	end
	if levelOverride then
		level = m_min(levelOverride, #grantedEffect.levels)
	end

	local item = base and makeWeapon(base, extraLines)
	equipWeapon(item, dual)
	setMainSkill(skillId, level)

	local mainEnv = build.calcsTab.mainEnv
	local mainSkill = mainEnv and mainEnv.player.mainSkill
	if not mainSkill then return nil end

	local bm = baseMultiplierOf(mainSkill)
	local out = build.calcsTab.mainOutput
	local row = section(out, "MainHand")
	local offRow = section(out, "OffHand")
	local flat = flatBaseOf(row, bm)
	-- PoB's own added damage multiplier: `addedMult` from CalcOffence.lua:4134.
	-- For minions it is the monster damage coefficient (CalcActiveSkill.lua:722
	-- makes AddedDamage MORE = (damage - 1) * 100), for attacks it is 1.
	local addedMult = calcLib.mod(mainSkill.skillModList, mainSkill.skillCfg, "AddedPhysicalDamage", "AddedDamage")

	-- The stat set can scale the skill's own base by an effectiveness factor
	-- (`CalcTools.lua:189-194`) which the added flat does not receive, so `flatBase`
	-- is not the real denominator for such skills.  Report the raw values.
	local statSetIndex = mainSkill.activeEffect.statSet and mainSkill.activeEffect.statSet.index
	local statSetData = statSetIndex and grantedEffect.statSets and grantedEffect.statSets[statSetIndex]
	local statSetInfo
	if statSetData then
		statSetInfo = {
			label = statSetData.label,
			baseEffectiveness = statSetData.baseEffectiveness,
			incrementalEffectiveness = statSetData.incrementalEffectiveness,
		}
	end

	local entry = {
		mainSkillName = mainSkill.activeEffect and mainSkill.activeEffect.grantedEffect.name,
		hasMinion = mainSkill.minion ~= nil,
		id = skillId,
		name = grantedEffect.name,
		gemLevel = level,
		gemReqLevel = grantedEffect.levels[level].levelRequirement,
		attackTimeFromData = grantedEffect.levels[level].attackTime,
		castTime = grantedEffect.castTime,
		enemyLevel = mainEnv and mainEnv.enemyLevel,
		cfgEnemyLevel = build.configTab.enemyLevel,
		weaponType = base and base.type,
		weaponBase = base and base.name,
		weaponBaseAvg = base and base.avg,
		weaponAttackRate = item and item.weaponData[1] and item.weaponData[1].AttackRate,
		baseMultiplier = bm,
		addedMult = addedMult,
		flatBase = flat,
		averageDamage = row and row.AverageDamage,
		outAverageDamage = out.AverageDamage,
		physMinBase = row and row.PhysicalMinBase,
		physMaxBase = row and row.PhysicalMaxBase,
		speed = row and row.Speed,
		-- Dual wielding: the off hand pass has its own flat base.  A skill that
		-- alternates hands adds the two bases and halves (`combineStat(.., "DPS")`,
		-- CalcOffence.lua:2681-2685), so the attack's flat base is the average of
		-- the hands; a skill that hits with both at once (`combinesHitsWhenDualWielding`)
		-- adds them and the gain is computed on each hand separately.
		offHand = offRow and {
			flatBase = flatBaseOf(offRow, bm),
			averageDamage = offRow.AverageDamage,
			physMinBase = offRow.PhysicalMinBase,
			physMaxBase = offRow.PhysicalMaxBase,
			speed = offRow.Speed,
		},
		bothWeaponAttack = mainSkill.skillFlags and mainSkill.skillFlags.bothWeaponAttack or false,
		combinesHits = mainSkill.skillData and mainSkill.skillData.combinesHitsWhenDualWielding or false,
		doubleHits = mainSkill.skillData and mainSkill.skillData.doubleHitsWhenDualWielding or false,
		statSet = statSetInfo,
		-- When the flat base is missing, report what the pass row holds: these
		-- skills have no weapon-based damage to measure the added damage against.
		mainHandKeys = (not flat and row) and (function()
			local keys = { }
			for k, v in pairs(row) do
				if type(v) == "number" then keys[#keys + 1] = k .. "=" .. tostring(v) end
			end
			table.sort(keys)
			return keys
		end)(),
		outKeys = (not row) and (function()
			local keys = { }
			for k, v in pairs(out) do
				if type(v) == "table" then keys[#keys + 1] = k end
			end
			table.sort(keys)
			return keys
		end)(),
	}

	if mainSkill.minion then
		local minionData = mainSkill.minion.minionData
		entry.minion = {
			type = mainSkill.minion.type,
			name = minionData and minionData.name,
			level = mainSkill.minion.level,
			damage = minionData and minionData.damage,
			attackTime = minionData and minionData.attackTime,
			baseDamageIgnoresAttackSpeed = minionData and minionData.baseDamageIgnoresAttackSpeed or false,
			-- Spectres/beasts scale their monster-table base by this hidden "Damage"
			-- MORE (CalcPerform.lua:1093, SpectreBeastDamageFixup); it is NOT part of
			-- PhysicalMinBase, so a spectre's raw flatBase is understated without it.
			hiddenDamageFixup = mainSkill.minion.hiddenDamageFixup,
		}
		local minionRow = section(out, "Minion")
		-- A minion attack writes its pass output to the minion's own MainHand,
		-- the same way the player's attacks write to output.MainHand.
		local minionPassRow = (minionRow and minionRow.MainHand) or minionRow
		entry.minion.avgHit = minionRow and minionRow.AverageHit
		entry.minion.physMinBase = minionPassRow and minionPassRow.PhysicalMinBase
		entry.minion.physMaxBase = minionPassRow and minionPassRow.PhysicalMaxBase
		entry.minion.minionRowKeys = opts.probe and (function()
			local keys = { }
			for k, v in pairs(minionRow or { }) do
				if type(v) == "number" then keys[#keys + 1] = k .. "=" .. tostring(v) end
			end
			table.sort(keys)
			return keys
		end)()
		local minionSkill = mainSkill.minion.mainSkill
		entry.minion.flatBase = flatBaseOf(minionPassRow, baseMultiplierOf(minionSkill))
		entry.minion.addedMult = minionSkill and calcLib.mod(minionSkill.skillModList, minionSkill.skillCfg, "AddedPhysicalDamage", "AddedDamage")
		entry.minion.averageDamage = minionRow and minionRow.AverageDamage
		-- The flat base range before the skill's multiplier: PoB's own BASE sums.
		entry.minion.baseMin = minionPassRow and minionPassRow.PhysicalMinBase
		entry.minion.baseMax = minionPassRow and minionPassRow.PhysicalMaxBase
		entry.minion.speed = minionRow and (minionRow.HitSpeed or minionRow.Speed)
		-- PoB's own sums: the flat added damage the minion receives, and the
		-- monster base range that is used as its "weapon".
		entry.minion.addedMinSum = minionSkill and minionSkill.skillModList:Sum("BASE", minionSkill.skillCfg, "PhysicalMin")
		entry.minion.addedMaxSum = minionSkill and minionSkill.skillModList:Sum("BASE", minionSkill.skillCfg, "PhysicalMax")
		entry.minion.baseMultiplier = minionSkill and baseMultiplierOf(minionSkill)
		entry.minion.minionSkillName = minionSkill and minionSkill.activeEffect.grantedEffect.name
		entry.minion.minionSkillId = minionSkill and minionSkill.activeEffect.grantedEffect.id
		-- Added damage only reaches a minion through its Attack skills: the Tactician
		-- mod and `AddedDamage` are gated by SkillType.Attack, so a spell-based minion
		-- skill (Kelari, Artillery Squad's Death From Above) gets nothing.
		entry.minion.isAttack = minionSkill and minionSkill.skillTypes and minionSkill.skillTypes[SkillType.Attack] or false
		-- The parent's multiplier that feeds the PercentStat mod of "Watch How I Do It".
		entry.minion.parentMainHandMult = build.calcsTab.mainEnv.modDB:Sum("BASE", nil, "Multiplier:MainHandDamageToAllies")
		entry.minion.weaponFlatAvg = mainSkill.minion.weaponData1
			and ((mainSkill.minion.weaponData1.PhysicalMin or 0) + (mainSkill.minion.weaponData1.PhysicalMax or 0)) / 2
	end
	return entry
end

-- Resolve a `--spectre=` query (a monster metadata id containing "/", or a
-- monster name) to the list of matching ids in data.minions.  A name can map to
-- several ids (e.g. "Powered Zealot" has a Spear and a Daggers variant), so all
-- matches are returned; an exact name match wins over a partial one.
local function resolveSpectres(query)
	local exact, partial = { }, { }
	for id, minion in pairs(data.minions) do
		local name = minion.name or ""
		if id == query then
			exact[#exact + 1] = id
		elseif name == query then
			exact[#exact + 1] = id
		elseif name:lower():find(query:lower(), 1, true) then
			partial[#partial + 1] = id
		end
	end
	local ids = #exact > 0 and exact or partial
	table.sort(ids)
	return ids
end

local function isCandidate(skillId)
	local grantedEffect = data.skills[skillId]
	if EXCLUDED_SKILLS[skillId] then return false end
	if not grantedEffect or grantedEffect.support or grantedEffect.hidden then return false end
	if not grantedEffect.skillTypes then return false end
	return grantedEffect.skillTypes[SkillType.Attack] or grantedEffect.skillTypes[SkillType.Minion]
end

-- The reference weapon base a skill should use, the lowest (`min`) or highest
-- (`max`) of the types the skill can wield.  A skill whose weaponTypes are only
-- "None" is unarmed and gets no base.
local function weaponBaseFor(skillId, mode)
	local best, bestAvg
	local types = { }
	for weaponType in pairs(data.skills[skillId].weaponTypes or { }) do
		t_insert(types, weaponType)
	end
	-- Several types tie on base damage (the T1 prefixes add the same flat and the
	-- same percent to every base), so sort the types to make the choice stable.
	table.sort(types)
	for _, weaponType in ipairs(types) do
		local base = bestBase(weaponType, mode)
		if base and ((not bestAvg) or (mode == "min" and base.avg < bestAvg) or base.avg > bestAvg) then
			best, bestAvg = base, base.avg
		end
	end
	return best
end

-- One reference weapon per weapon type, as PoB parses it: the lowest (`min`) or
-- highest (`max`) base of the type at item level 82.
local function weaponReport(mode)
	local rows = { }
	local types = { }
	for _, base in pairs(data.itemBases) do
		if base.weapon and base.weapon.PhysicalMin then types[base.type] = true end
	end
	local sortedTypes = { }
	for type in pairs(types) do t_insert(sortedTypes, type) end
	table.sort(sortedTypes)
	for _, weaponType in ipairs(sortedTypes) do
		local base = bestBase(weaponType, mode)
		if base then
			local item = makeWeapon(base)
			local wd = item.weaponData and item.weaponData[1]
			rows[#rows + 1] = {
				mode = mode, type = weaponType, base = base.name, baseAvg = base.avg,
				sockets = base.sockets, needRunes = m_max(base.sockets + RUNE_COUNT_OFFSET, 0), reqLevel = base.reqLevel,
				runesApplied = #item.runes,
				physMin = wd and wd.PhysicalMin, physMax = wd and wd.PhysicalMax,
				attackRate = wd and wd.AttackRate,
				flatAvg = wd and ((wd.PhysicalMin or 0) + (wd.PhysicalMax or 0)) / 2,
			}
		end
	end
	return rows
end

local mainEnv = build.calcsTab.mainEnv
local report = {
	level = CHAR_LEVEL, itemLevel = ITEM_LEVEL, quality = QUALITY, delta = DELTA,
}

	if opts.at then
		-- `--at=<skillId>[:<gemLevel>][:<weaponType>]` scans exactly one skill at a
		-- pinned gem level, with a reference weapon of that type equipped (weapon type
		-- "none" or "-" leaves the slots empty).  Used to compare a skill's own base
		-- with and without a weapon, and to override the level a level 40 character
		-- would normally be capped at.
		local skillId, level, weaponType = opts.at:match("^([^:]+):?([^:]*):?(.*)$")
		level = tonumber(level) or gemLevelFor(skillId)
		weaponType = (weaponType and weaponType ~= "" and weaponType ~= "-" and weaponType ~= "none") and weaponType or nil
		local base = weaponType and bestBase(weaponType, "max") or nil
		local entry = scan(skillId, base, nil, level)
		local delta = opts.delta or DELTA
		local f = entry and entry.flatBase
		local a = f and delta * (entry.addedMult or 1)
		report.atProbe = {
			skillId = skillId, gemLevel = level, gemReqLevel = entry and entry.gemReqLevel,
			weaponType = weaponType, weapon = base and base.name,
			baseMultiplier = entry and entry.baseMultiplier,
			flatBase = f, addedMult = entry and entry.addedMult,
			withAdded = a and f + a,
			gain = a and a / f * 100,
			averageDamage = entry and entry.averageDamage,
			averageDamageWithAdded = (entry and entry.averageDamage) and entry.averageDamage + a * (entry.baseMultiplier or 1),
			-- The stat set can scale the skill's own base by an effectiveness factor
			-- (`CalcTools.lua:189-194`) that the added flat does not get, in which case
			-- `flatBase` is not the real denominator.  Report the raw values.
			statSet = entry and entry.statSet,
			entry = entry,
		}
	end

	if opts.dual then
		-- `--dual=<skillId>`: scan that attack skill with the same reference weapon
		-- in both hands, to see how PoB combines the two hands' flat bases.
		-- The weapon type can be pinned with `--dual=<skillId>:<type>`; the default
		-- is the Dagger, the smallest one hand base.
		local skillId, weaponType = opts.dual:match("^([^:]+):(.*)$")
		if not skillId then
			skillId, weaponType = opts.dual, "Dagger"
		end
		local base = bestBase(weaponType, "max")
		local delta = opts.delta or DELTA
		report.dualProbe = {
			skillId = skillId, weaponType = weaponType, weapon = base and base.name, delta = delta,
		}
		local main = scan(skillId, base, nil, nil, false)
		local dual = scan(skillId, base, nil, nil, true)
		local probe = report.dualProbe
		probe.weaponMin = main and main.physMinBase
		probe.weaponMax = main and main.physMaxBase
		probe.weaponFlatAvg = main and main.flatBase
		probe.mainHandOnly = main
		probe.bothHands = dual
		-- How PoB combines the hands (`combineStat`, CalcOffence.lua:2600-2686):
		-- `AverageDamage` is the sum of the hands for a combined hit
		-- (`combinesHitsWhenDualWielding`), otherwise the average, and the attack
		-- speed is the harmonic mean (alternating) or the sum (double hits).
		-- The added flat damage lands in each hand's base separately
		-- (`CalcOffence.lua:4135` uses that hand's `source`), so the relative gain
		-- is delta / handFlat for all three modes.
		if main and main.flatBase and dual and dual.offHand and dual.offHand.flatBase then
			local f, off = main.flatBase, dual.offHand.flatBase
			local a = delta * (main.addedMult or 1)
			local speed = dual.speed or 0
			local avg = dual.averageDamage or 0
			probe.hands = {
				mainFlat = f, offFlat = off,
				mainWithAdded = f + a, offWithAdded = off + a,
				gainPerHand = a / f * 100,
				combinedFlat = dual.combinesHits and (f + off) or ((f + off) / 2),
				combinedWithAdded = dual.combinesHits and (f + a + off + a) or ((f + a + off + a) / 2),
				speed = speed,
				averageDamage = avg,
				averageDamageWithAdded = dual.combinesHits and (avg + 2 * a * (dual.baseMultiplier or 1)) or (avg + a * (dual.baseMultiplier or 1)),
			}
		end
		-- Each hand gets the whole added flat damage (addedMult = 1 for attacks),
		-- so an alternating attack's flat base grows by delta and the gain is
		-- delta / weaponFlat.  A combined hit grows by 2 * delta over 2 * flat,
		-- the same ratio; a double hit is delta / flat as well.
		probe.gainPerHand = main and main.flatBase and delta * (main.addedMult or 1) / main.flatBase * 100
		probe.combinedFlatAvg = dual and dual.flatBase
		probe.combinedGain = dual and dual.flatBase and delta * (dual.addedMult or 1) / dual.flatBase * 100
		-- What each hand's base becomes with the added flat damage: every hand gets
		-- the full delta (`addedMult` = 1 for attacks), so compare the sums.
		if main and main.flatBase then
			local f = main.flatBase
			local a = delta * (main.addedMult or 1)
			local bm = main.baseMultiplier or 1
			probe.oneHand = { flat = f, withAdded = f + a, gain = a / f * 100 }
			probe.twoHandsAlternating = { flat = f, withAdded = f + a, gain = a / f * 100 }
			probe.twoHandsCombined = { flat = 2 * f, withAdded = 2 * (f + a), gain = a / f * 100 }
			-- The actual output numbers PoB reports, for the tooltip comparison:
			-- `AverageDamage` already includes the skill's own multiplier.
			local avg = main.averageDamage
			local offAvg = dual and dual.offHand and dual.offHand.averageDamage
			probe.output = {
				mainHandAverageDamage = avg,
				mainHandWithAdded = avg and avg + a * bm,
				bothHandsAverageDamage = dual and dual.averageDamage,
				bothHandsWithAdded = (dual and dual.averageDamage) and
					(dual.averageDamage + (dual.combinesHits and 2 or 1) * a * bm),
				speed = dual and dual.speed,
				speedWithAdded = dual and dual.speed,
			}
		end
	end

	if opts.gem then
		-- `--gem=N`: one summon gem at that gem level, so the tooltip numbers can be
		-- compared with the formula.  `minionLevelTable[N]` is the minion level and
		-- the minion's skill level is the highest with `levelRequirement <= minionLevel`
		-- (`CalcActiveSkill.lua:1171-1178`).
		local minionLevel = data.minionLevelTable[opts.gem] or opts.gem
		local entry = scan("SummonSkeletalSnipersPlayer", nil, nil, opts.gem)
		local m = entry and entry.minion
		report.gemLevel = opts.gem
		report.minionProbe = entry
		report.formula = m and {
			monsterTable = math.floor(monsterAllyDamageTable[minionLevel]),
			monsterMinionLevel = minionLevel,
			damage = m.damage,
			baseMin = m.baseMin, baseMax = m.baseMax,
			baseMultiplier = m.baseMultiplier,
			formulaMin = m.baseMin * m.baseMultiplier,
			formulaMax = m.baseMax * m.baseMultiplier,
			formulaAvg = (m.baseMin + m.baseMax) / 2 * m.baseMultiplier,
			addedMult = m.addedMult,
		}
		-- The minion's own skill is a hidden "Basic Attack" gem, so it carries no
		-- gem level of its own: only the stat set's `incrementalEffectiveness`
		-- (`Data/Skills/minion.lua:132`) scales it, and PoB folds that into
		-- `baseMultiplier`.  Read it to see the percentage part of the tooltip.
		local ms = entry and mainEnv.player.mainSkill
		local minionSkill = ms and ms.minion and ms.minion.mainSkill
		report.formula.effBaseMultiplier = minionSkill and baseMultiplierOf(minionSkill)
		report.formula.effInc = minionSkill and minionSkill.skillData.incrementalEffectiveness
		-- The percentage part: CalcTools.lua:189-194 interpolates the skill's
		-- effectiveness by its actor level (the minion level), with
		-- `SkillDamageBaseEffectiveness` from the game constants.
		local gk = data.gameConstants or { }
		local incEff = minionSkill and minionSkill.skillData.incrementalEffectiveness
		if incEff then
			local base = gk.SkillDamageBaseEffectiveness or 1
			local eff = base * (1 + incEff * (minionLevel - 1))
			report.formula.effectiveness = {
				base = base, incEff = incEff, actorLevel = minionLevel,
				multiplier = eff,
				withAddedMin = m.baseMin + opts.delta * m.addedMult,
				withAddedMax = m.baseMax + opts.delta * m.addedMult,
				withAddedAvg = (m.baseMin + m.baseMax) / 2 * eff + opts.delta * m.addedMult * eff,
			}
		end
	end

	if #opts.spectres > 0 then
		-- `--spectre=<id|name>`: scan the Raise Spectre gem (SummonSpectrePlayer)
		-- at gem level 40 (minion level 80) for each matching monster, so a spectre's
		-- base damage can be compared with the summon gems.  The spectre is chosen
		-- through `build.spectreList`, not the gem's (empty) minionList.
		report.spectres = { }
		for _, query in ipairs(opts.spectres) do
			local ids = resolveSpectres(query)
			if #ids == 0 then
				report.spectres[#report.spectres + 1] = { query = query, notFound = true }
			end
			for _, id in ipairs(ids) do
				build.spectreList = { id }
				build.beastList = { }
				local entry = scan("SummonSpectrePlayer", nil, nil, MINION_GEM_LEVEL)
				report.spectres[#report.spectres + 1] = {
					query = query,
					id = id,
					spectreList = build.spectreList,
					entry = entry,
				}
			end
		end
		build.spectreList = { }
	end

	if opts.probe then
	-- Reference weapons per type: highest and lowest base, as PoB parses them.
	report.weapons = weaponReport("max")
	report.weaponsMin = weaponReport("min")
	-- Tactician's "Watch How I Do It": allies in your Presence gain added Attack
	-- Damage equal to 25% of your main hand Weapon's damage (tree node 16249).
	-- PoB parses that line into flag("GainMainHandDmgFromParent") plus
	-- Multiplier:MainHandDamageToAllies, and CalcOffence.lua:820-833 turns it
	-- into added PhysicalMin/Max for the minion's Attack skills.  Check the
	-- added amount lands in full by scanning with and without the mod line.
	local notableLine = "Allies in your Presence gain added Attack Damage equal to 25% of your main hand Weapon's damage"
	local bowBase = bestBase("Bow", "max")
	local maceBase = bestBase("One Hand Mace", "max")
	local plainBow = makeWeapon(bowBase)
	local plainMace = makeWeapon(maceBase)

	local tacticianWithout = scan("SupportingFirePlayer", bowBase)
	local tacticianWith = scan("SupportingFirePlayer", bowBase, { notableLine })
	local zombieWithout = scan("RaiseZombiePlayer", maceBase)
	local zombieWith = scan("RaiseZombiePlayer", maceBase, { notableLine })
	local bearWithout = scan("WildProtectorPlayer", maceBase)
	local bearWith = scan("WildProtectorPlayer", maceBase, { notableLine })
	-- A Companion-named minion: the `AddedDamage` multiplier mod is excluded for
	-- names matching "Companion", so its added damage is not scaled by the coefficient.
	local cackleWithout = scan("HyenaCacklePlayer", maceBase)
	local cackleWith = scan("HyenaCacklePlayer", maceBase, { notableLine })

	local groups = { }
	for index, socketGroup in ipairs(build.skillsTab.socketGroupList) do
		local gem = socketGroup.gemList[1]
		groups[#groups + 1] = {
			index = index, source = socketGroup.source, slot = socketGroup.slot,
			gemId = gem and gem.gemId, skillId = gem and gem.skillId,
			gemLevel = gem and gem.level, mainActiveSkill = socketGroup.mainActiveSkill,
			enabled = socketGroup.enabled,
		}
	end
	report.groups = groups
	report.mainSocketGroup = build.mainSocketGroup

	report.tactician = {
		modLine = notableLine,
		bowMin = plainBow.weaponData[1].PhysicalMin,
		bowMax = plainBow.weaponData[1].PhysicalMax,
		expectedBowAdded = (plainBow.weaponData[1].PhysicalMin + plainBow.weaponData[1].PhysicalMax) / 2 * 0.25,
		maceMin = plainMace.weaponData[1].PhysicalMin,
		maceMax = plainMace.weaponData[1].PhysicalMax,
		expectedMaceAdded = (plainMace.weaponData[1].PhysicalMin + plainMace.weaponData[1].PhysicalMax) / 2 * 0.25,
		tacticianWithout = tacticianWithout,
		tacticianWith = tacticianWith,
		zombieWithout = zombieWithout,
		zombieWith = zombieWith,
		bearWithout = bearWithout,
		bearWith = bearWith,
		cackleWithout = cackleWithout,
		cackleWith = cackleWith,
	}
end

if opts.all or opts.minions or opts.attacks then
	local results = { }
	local ids = { }
	for skillId in pairs(data.skills) do
		if isCandidate(skillId) then t_insert(ids, skillId) end
	end
	table.sort(ids)
	for _, skillId in ipairs(ids) do
		local grantedEffect = data.skills[skillId]
		local isMinion = grantedEffect.skillTypes[SkillType.Minion]
		local isAttack = grantedEffect.skillTypes[SkillType.Attack]
		-- The reference weapon of each type is its strongest base, as specified.
		local mode = "max"
		if (opts.all or opts.minions) and isMinion then
			local entry = scan(skillId, weaponBaseFor(skillId, mode))
			if entry then t_insert(results, entry) end
		elseif (opts.all or opts.attacks) and isAttack then
			local entry = scan(skillId, weaponBaseFor(skillId, mode))
			if entry then t_insert(results, entry) end
		end
	end
	report.results = results
	report.weaponsMin = weaponReport("min")
	report.weaponsMax = weaponReport("max")
end

report.config = {
	enemyIsBoss = build.configTab.input.enemyIsBoss,
	enemyLevelInput = build.configTab.input.enemyLevel,
	enemyLevelUsed = build.calcsTab.mainEnv and build.calcsTab.mainEnv.enemyLevel,
	maxEnemyLevel = data.misc.MaxEnemyLevel,
}

io.write(dkjson.encode(report, { indent = opts.indent and "  " or nil }) .. "\n")
