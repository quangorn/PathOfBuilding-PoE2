-- Path of Building headless party-support probe.
--
-- Applies one or more support builds to a target build and reports how each
-- support changes the target's DPS and EHP.  Everything is computed by PoB
-- itself; this script only reads `output` and does arithmetic on it.
--
-- Usage (from the repository's `src/` directory):
--
--   luajit ../tools/pob/boot.lua ../tools/pob/party.lua <target.xml> \
--       <support1.xml> [<support2.xml> ...] [--indent] [--metric <key>]...
--
-- Prints one JSON object on stdout.  Diagnostics go to stderr.
--
-- How it works (mirrors the GUI Party tab):
--   1. Load the target build, read its baseline `mainOutput`.
--   2. For each support: load it, force `enableExportBuffs`, rebuild, and pull
--      the exported buff text (`Aura`, `Curse`, `Warcry`, `Link`, `PlayerMods`,
--      `EnemyConditions`, `EnemyMods`) exactly as the "Export Support" checkbox
--      would have written into the support's XML.
--   3. Reload the target fresh, inject that text as `<ImportedBuffs>` nodes via
--      `partyTab:Load`, rebuild, and read the new `mainOutput`.
--   4. Delta = with-support / baseline - 1.
--
-- The target build is reloaded for every support, so supports never stack and
-- there is nothing to roll back.

local dkjson = require "dkjson"

local DEFAULT_METRICS = {
	"TotalDPS", "TotalDot", "TotalDotDPS", "WithDotDPS", "CombinedDPS",
	"FullDPS", "SkillDPS", "Minion.TotalDPS", "Minion.CombinedDPS",
	"TotalEHP", "Life", "EnergyShield", "Ward",
	"Armour", "Evasion", "FireMaximumHitTaken", "ColdMaximumHitTaken",
	"LightningMaximumHitTaken", "ChaosMaximumHitTaken",
	"PhysicalMaximumHitTaken", "EHPSurvivalTime",
}

-- Read a possibly-nested output key ("Minion.TotalDPS").
local function getField(output, key)
	local cur = output
	for part in key:gmatch("[^%.]+") do
		if type(cur) ~= "table" then return nil end
		cur = cur[part]
	end
	return cur
end

-- ExportedBuffs name (what partyTab:exportBuffs expects) -> ImportedBuffs name
-- (what partyTab:Load consumes).  This is the same mapping PartyTab:Save uses.
local EXPORT_TO_IMPORT = {
	{ exp = "PlayerMods",     imp = "PartyMemberStats" },
	{ exp = "Aura",           imp = "Aura" },
	{ exp = "Curse",          imp = "Curse" },
	{ exp = "Warcry",         imp = "Warcry Skills" },
	{ exp = "Link",           imp = "Link Skills" },
	{ exp = "EnemyConditions", imp = "EnemyConditions" },
	{ exp = "EnemyMods",      imp = "EnemyMods" },
}

local function parseArgs(argv)
	local opts = { supports = {}, metrics = {}, indent = false, maxSupport = false, fixParentStats = false, fixPartyConditions = false, replaceCurses = false, fixAllyWeaponBuffs = true, enemy = "Boss", enemyLevel = 82, enemyRes = {}, topMinions = 1, config = {} }
	local i = 1
	while i <= #argv do
		local a = argv[i]
		if a == "--metric" then
			opts.metrics[#opts.metrics + 1] = argv[i + 1]
			i = i + 2
		elseif a == "--indent" then
			opts.indent = true
			i = i + 1
		elseif a == "--max-support" then
			opts.maxSupport = true
			i = i + 1
		elseif a == "--fix-parent-stats" then
			opts.fixParentStats = true
			i = i + 1
		elseif a == "--fix-party-conditions" then
			opts.fixPartyConditions = true
			i = i + 1
		elseif a == "--replace-curses" then
			opts.replaceCurses = true
			i = i + 1
		elseif a == "--fix-ally-weapon-buffs" then
			opts.fixAllyWeaponBuffs = true
			i = i + 1
		elseif a == "--no-fix-ally-weapon-buffs" then
			opts.fixAllyWeaponBuffs = false
			i = i + 1
		elseif a == "--config" then
			local k, v = argv[i + 1]:match("^([%w_]+)=(.*)$")
			if k then opts.config[k] = tonumber(v) or v end
			i = i + 2
		elseif a == "--top-minions" then
			opts.topMinions = tonumber(argv[i + 1]) or 1
			i = i + 2
		elseif a == "--enemy" then
			opts.enemy = argv[i + 1]
			i = i + 2
		elseif a == "--enemy-level" then
			opts.enemyLevel = tonumber(argv[i + 1])
			i = i + 2
		elseif a == "--enemy-res" then
			local t, v = argv[i + 1]:match("^([%a]+)=([%-%d%.]+)$")
			if t then opts.enemyRes[t:lower()] = tonumber(v) end
			i = i + 2
		elseif a == "--main-skill" then
			opts.mainSkill = argv[i + 1]
			i = i + 2
		else
			if not opts.target then
				opts.target = a
			else
				opts.supports[#opts.supports + 1] = a
			end
			i = i + 1
		end
	end
	if not opts.target then
		io.stderr:write("party.lua: missing <target.xml>\n")
		os.exit(2)
	end
	if #opts.supports == 0 then
		io.stderr:write("party.lua: missing <support.xml>...\n")
		os.exit(2)
	end
	if #opts.metrics == 0 then
		opts.metrics = DEFAULT_METRICS
	end
	return opts
end

local function readFile(path)
	local fh, err = io.open(path, "rb")
	if not fh then
		error("cannot read '" .. path .. "': " .. tostring(err))
	end
	local data = fh:read("*a")
	fh:close()
	return data
end

local function pick(output, metrics)
	local row, missing = {}, {}
	for _, key in ipairs(metrics) do
		local value = getField(output, key)
		if value == nil then
			missing[#missing + 1] = key
		else
			row[key] = value
		end
	end
	return row, missing
end

local function ratio(value, base)
	if type(value) ~= "number" or type(base) ~= "number" or base == 0 then
		return nil
	end
	return value / base - 1
end

-- Config values forced on when --max-support is set, so conditional support
-- contributions (banners behind "BannerPlanted", wither behind WitheredStack)
-- are counted at their ceiling.  Applied to baseline and every support alike,
-- so the delta stays apples-to-apples.
local MAX_SUPPORT_CONFIG = {
	bannerPlanted = true,                    -- Condition:BannerPlanted
	multiplierWitheredStackCount = 10,       -- enemy Multiplier:WitheredStack (max)
	enemyCriticalWeaknessStacks = 0,         -- avoid double-counting Malice's Critical Weakness
}

local opts
local ENEMY_RES_VAR = { fire = "enemyFireResist", cold = "enemyColdResist", lightning = "enemyLightningResist", chaos = "enemyChaosResist" }

-- Enemy the DPS/EHP is measured against (default: Boss, level 82).
local function applyEnemyConfig()
	build.configTab.input["enemyIsBoss"] = opts.enemy
	if opts.enemyLevel then build.configTab.input["enemyLevel"] = opts.enemyLevel end
	for t, v in pairs(opts.enemyRes) do
		local var = ENEMY_RES_VAR[t]
		if var then build.configTab.input[var] = v end
	end
	for k, v in pairs(opts.config) do
		build.configTab.input[k] = v
	end
	-- Avoid double-counting Malice: the enemyCriticalWeaknessStacks config (default
	-- 10 stacks at +1% SelfCritChance each since upstream #2659) would add the same
	-- +10 on top of Malice; zero both input and placeholder.
	if opts.maxSupport then
		build.configTab.input["enemyCriticalWeaknessStacks"] = 0
		build.configTab.configSets[build.configTab.activeConfigSetId].placeholder["enemyCriticalWeaknessStacks"] = 0
	end
	build.configTab:BuildModList()
end

local function enemyReport()
	local set = build.configTab.configSets[build.configTab.activeConfigSetId]
	local inp, ph = set.input, set.placeholder
	local function eff(var)
		local v = inp[var]
		if v == nil or v == "" then v = ph[var] end
		return v
	end
	return {
		isBoss = inp.enemyIsBoss or "Boss",
		level = eff("enemyLevel"),
		fireResist = eff("enemyFireResist"),
		coldResist = eff("enemyColdResist"),
		lightningResist = eff("enemyLightningResist"),
		chaosResist = eff("enemyChaosResist"),
	}
end

-- Party curses share the target's slots; raise the cap so the support's own
-- curses (limited by the support's curse limit, not the target's) all land.
local MAX_CURSE_LIMIT = 10

local function applyMaxSupportConfig()
	for key, value in pairs(MAX_SUPPORT_CONFIG) do
		build.configTab.input[key] = value
	end
	build.configTab:BuildModList()
	build.configTab.modList:NewMod("EnemyCurseLimit", "BASE", MAX_CURSE_LIMIT, "PartySupport")
end

-- Pick the socket group whose primary (first) gem matches skillName, falling back
-- to any group where it is the main active skill.  Returns the 1-based index.
local function findSkillGroup(skillName)
	local list = build.skillsTab.socketGroupList
	local fallback
	for i, grp in ipairs(list) do
		local first = grp.gemList and grp.gemList[1]
		local firstNm = first and (first.nameSpec or (first.grantedEffect and first.grantedEffect.name))
		if firstNm == skillName then
			return i
		end
		local mainIdx = grp.mainActiveSkill or 1
		local mainGem = grp.gemList and grp.gemList[mainIdx]
		local mainNm = mainGem and (mainGem.nameSpec or (mainGem.grantedEffect and mainGem.grantedEffect.name))
		if mainNm == skillName and not fallback then
			fallback = i
		end
	end
	return fallback
end

local function setMainSkill(skillName)
	local idx = findSkillGroup(skillName)
	if idx then
		build.mainSocketGroup = idx
	end
	return idx
end

-- Try every socket group and keep the one with the highest effective DPS
-- (max of the player's TotalDPS and the minions' TotalDPS, so minion builds work).
local function pickMaxDpsSkill()
	local n = #build.skillsTab.socketGroupList
	local bestIdx, bestDps = 1, -1
	for i = 1, n do
		build.mainSocketGroup = i
		build.calcsTab:BuildOutput()
		local o = build.calcsTab.mainOutput
		local dps = math.max(o.TotalDPS or 0, (o.Minion and o.Minion.TotalDPS) or 0)
		if dps > bestDps then bestDps = dps; bestIdx = i end
	end
	build.mainSocketGroup = bestIdx
	build.calcsTab:BuildOutput()
	return bestIdx
end

-- Load a support build and return a map { ImportedBuffsName = text } holding
-- everything its "Export Support" would have produced.
-- Replace `PerStat ... actor=parent` mods (e.g. Blackened Heart's
-- "increased Magnitude of Unholy Might per 100 maximum Mana") with a flat value
-- computed from the support's own exported stats.  Through the Party-tab text
-- import the "parent" actor link is never established, so these mods evaluate to
-- 0 in PoB; this restores the intended magnitude.  See
-- docs/agents/pob-party-limitations.md.
local function fixModParentStat(mod, supportOutput)
	for i = 1, #mod do
		local tag = mod[i]
		if type(tag) == "table" and tag.type == "PerStat" and tag.actor == "parent" then
			local statValue = supportOutput[tag.stat]
			if type(statValue) == "number" then
				mod.value = mod.value * (statValue / (tag.div or 1))
				mod[i] = nil
			end
			return
		end
	end
end

local function flattenParentStatMods(buffExports, supportOutput)
	local function fixList(modList)
		if not modList then return end
		for _, mod in ipairs(modList) do
			fixModParentStat(mod, supportOutput)
		end
	end
	local function fixBuffMap(map)
		if not map then return end
		for _, data in pairs(map) do
			if type(data) == "table" then
				if data.modList then fixList(data.modList) end
				if data.MultiStat then
					for _, mod in ipairs(data) do fixModParentStat(mod, supportOutput) end
				elseif data.name then
					fixModParentStat(data, supportOutput)
				end
			end
		end
	end
	if buffExports.Aura then
		for name, data in pairs(buffExports.Aura) do
			if name == "otherEffects" then
				for _, inner in pairs(data) do fixList(inner.modList) end
			elseif name == "Vaal" then
				for _, inner in pairs(data) do fixList(inner.modList) end
			elseif type(data) == "table" and data.modList then
				fixList(data.modList)
			end
		end
	end
	fixBuffMap(buffExports.Curse)
	fixBuffMap(buffExports.Warcry)
	fixBuffMap(buffExports.Link)
	fixBuffMap(buffExports.EnemyMods)
end

-- "Watch How I Do It" (Tactician ascendancy): allies gain added attack damage
-- = 25% of the support's main-hand weapon damage. Exported as the player-only
-- `GainMainHandDmgFromParent` flag (no parent in the target's calc), so add the
-- flat value to the player and to minions (MinionModifier).
local function mainHandQuarterDamage()
	local slot = build.itemsTab.slots["Weapon 1"]
	local item = slot and build.itemsTab.items[slot.selItemId]
	local wd = item and item.weaponData
	if type(wd) == "table" and wd[1] then
		return 0.25 * (wd[1].PhysicalMin or 0), 0.25 * (wd[1].PhysicalMax or 0)
	end
	return 0, 0
end

local function applyAllyWeaponBuffsFix(be)
	if not be.Aura or not be.Aura.extraAura or not be.Aura.extraAura.modList then return end
	local ml = be.Aura.extraAura.modList
	local has = false
	for _, m in ipairs(ml) do
		if m.name == "GainMainHandDmgFromParent" then has = true; break end
	end
	if not has then return end
	local mn, mx = mainHandQuarterDamage()
	if mx <= 0 then return end
	-- Same shape as Kraken Blow's FireMin/Max: PhysicalMin/Max BASE, Attack keyword.
	local mnMod = modLib.createMod("PhysicalMin", "BASE", mn, nil, ModFlag.Attack, 0)
	mnMod.source = "Watch How I Do It"
	ml:AddMod(mnMod)
	local mxMod = modLib.createMod("PhysicalMax", "BASE", mx, nil, ModFlag.Attack, 0)
	mxMod.source = "Watch How I Do It"
	ml:AddMod(mxMod)
end

local function extractSupportBuffs(xmlText, name, fixParentStats, fixAllyWeaponBuffs)
	loadBuildFromXML(xmlText, name)
	build.partyTab.enableExportBuffs = true
	build.calcsTab:BuildOutput()
	if fixParentStats then
		flattenParentStatMods(build.partyTab.buffExports, build.calcsTab.mainOutput)
	end
	if fixAllyWeaponBuffs then
		applyAllyWeaponBuffsFix(build.partyTab.buffExports)
	end
	local be = build.partyTab.buffExports
	-- Capture curse names before exportBuffs mutates be.Curse.
	local curseNames = {}
	if be.Curse then
		for cname in pairs(be.Curse) do curseNames[cname] = true end
	end
	local out = {}
	for _, pair in ipairs(EXPORT_TO_IMPORT) do
		local text = build.partyTab:exportBuffs(pair.exp)
		if text and text ~= "" then
			out[pair.imp] = text
		end
	end
	return out, curseNames
end

-- Disable the target's own curse gems whose name matches a support curse, so the
-- support's version takes the slot (PoB gives ally curses priority 0 and never
-- replaces by effect).  Returns the names it disabled.
local function disableTargetCurses(curseNames)
	local disabled = {}
	for _, grp in ipairs(build.skillsTab.socketGroupList) do
		for _, gem in ipairs(grp.gemList or {}) do
			local nm = gem.nameSpec or (gem.grantedEffect and gem.grantedEffect.name)
			if nm and curseNames[nm] and not disabled[nm] then
				gem.enabled = false
				disabled[nm] = true
			end
		end
	end
	local out = {}
	for name in pairs(disabled) do out[#out + 1] = name end
	table.sort(out)
	return out
end

-- Conditions that the calc handles through output["Current..."] and must NOT be
-- set bare (doing so crashes CalcPerform's chill/shock multiplier update).
local SKIP_BARE_CONDITION = { Chilled = true, ChilledConfig = true, Shocked = true }

-- Inject support buff text into the (freshly loaded) target's Party tab.
local function applySupportBuffs(buffText, fixPartyConditions)
	local nodes = { attrib = {} }
	for impName, text in pairs(buffText) do
		nodes[#nodes + 1] = { elem = "ImportedBuffs", attrib = { name = impName }, [1] = text }
	end
	build.partyTab:Load(nodes, "support")
	if fixPartyConditions and buffText["EnemyMods"] then
		-- Only the conditions actually referenced by an enemy mod, minus the special ailments.
		for cond in buffText["EnemyMods"]:gmatch("type=Condition/var=([%w:]+)") do
			if not SKIP_BARE_CONDITION[cond] then
				build.partyTab.enemyModList:NewMod("Condition:" .. cond, "FLAG", true, "PartyFix")
			end
		end
	end
	build.buildFlag = true
	build.calcsTab:BuildOutput()
end

opts = parseArgs({ ... })

local targetXML = readFile(opts.target)

local function effDps(o)
	return math.max(o.TotalDPS or 0, (o.Minion and o.Minion.TotalDPS) or 0)
end

-- Sum the effective DPS over the given group indices (party already set up).
local function sumGroupsDps(groups)
	local sum, lastOut = 0, nil
	for _, i in ipairs(groups) do
		build.mainSocketGroup = i
		build.calcsTab:BuildOutput()
		local o = build.calcsTab.mainOutput
		sum = sum + effDps(o)
		lastOut = o
	end
	return sum, lastOut
end

-- Baseline: target with no party support.
newBuild()
loadBuildFromXML(targetXML, opts.target)
applyEnemyConfig()
if opts.maxSupport then
	applyMaxSupportConfig()
end
local topGroups = {}
local mainGroupIdx
if opts.topMinions > 1 then
	local ranked = {}
	for i = 1, #build.skillsTab.socketGroupList do
		build.mainSocketGroup = i
		build.calcsTab:BuildOutput()
		ranked[#ranked + 1] = { i = i, dps = effDps(build.calcsTab.mainOutput) }
	end
	table.sort(ranked, function(a, b) return a.dps > b.dps end)
	for k = 1, math.min(opts.topMinions, #ranked) do topGroups[#topGroups + 1] = ranked[k].i end
	mainGroupIdx = topGroups[1]
elseif opts.mainSkill then
	mainGroupIdx = setMainSkill(opts.mainSkill)
	if not mainGroupIdx then
		io.stderr:write(("party.lua: main skill '%s' not found in target\n"):format(opts.mainSkill))
	end
	build.calcsTab:BuildOutput()
else
	mainGroupIdx = pickMaxDpsSkill()
end

local base, baseMissing
if opts.topMinions > 1 then
	local sum, lastOut = sumGroupsDps(topGroups)
	base = pick(lastOut, opts.metrics)
	base["TotalDPS"] = sum
	base["Minion.TotalDPS"] = sum
	base["Minion.CombinedDPS"] = sum
	baseMissing = {}
else
	base, baseMissing = pick(build.calcsTab.mainOutput, opts.metrics)
end

local report = {
	target = opts.target,
	class = build.spec.curClassName,
	ascendancy = build.spec.curAscendClassId and build.spec.curAscendClassName or nil,
	level = build.characterLevel,
	mainSkill = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
		and build.calcsTab.mainEnv.player.mainSkill.activeEffect
		and build.calcsTab.mainEnv.player.mainSkill.activeEffect.grantedEffect.name or nil,
	mainSkillOverride = opts.mainSkill,
	mainSkillAuto = opts.mainSkill == nil,
	mainSocketGroup = mainGroupIdx,
	topMinions = opts.topMinions,
	maxSupport = opts.maxSupport,
	fixParentStats = opts.fixParentStats,
	fixPartyConditions = opts.fixPartyConditions,
	fixAllyWeaponBuffs = opts.fixAllyWeaponBuffs,
	enemy = enemyReport(),
	config = build.configTab.input,
	baseMissing = baseMissing,
	base = base,
	supports = {},
}

for _, supportPath in ipairs(opts.supports) do
	local supportXML = readFile(supportPath)
	local buffText, curseNames = extractSupportBuffs(supportXML, supportPath, opts.fixParentStats, opts.fixAllyWeaponBuffs)

	-- Fresh target, then apply this support only.
	loadBuildFromXML(targetXML, opts.target)
	if mainGroupIdx then
		build.mainSocketGroup = mainGroupIdx
	end
	applyEnemyConfig()
	if opts.maxSupport then
		applyMaxSupportConfig()
	end
	local replacedCurses
	if opts.replaceCurses then
		replacedCurses = disableTargetCurses(curseNames)
	end
	applySupportBuffs(buffText, opts.fixPartyConditions)

	local row, missing
	if opts.topMinions > 1 then
		local sum, lastOut = sumGroupsDps(topGroups)
		row = pick(lastOut, opts.metrics)
		row["TotalDPS"] = sum
		row["Minion.TotalDPS"] = sum
		row["Minion.CombinedDPS"] = sum
		missing = {}
	else
		row, missing = pick(build.calcsTab.mainOutput, opts.metrics)
	end
	local deltas = {}
	for key, value in pairs(row) do
		deltas[key] = ratio(value, base[key])
	end
	report.supports[#report.supports + 1] = {
		support = supportPath,
		replacedCurses = replacedCurses,
		appliedBuffs = (function()
			local names = {}
			for name in pairs(buffText) do names[#names + 1] = name end
			table.sort(names)
			return names
		end)(),
		metrics = row,
		delta = deltas,
		missing = missing,
	}
end

io.write(dkjson.encode(report, { indent = opts.indent and "  " or nil }) .. "\n")