-- Per-unit breakdown of a support build's contribution.
--
-- Usage (from the repository's `src/` directory):
--   luajit ../tools/pob/boot.lua ../tools/pob/party_breakdown.lua <target.xml> \
--       <support.xml> [--main-skill <name>] [--no-max-support] [--indent] \
--       [--metric <key>]...
--
-- For a single support, applies each exported buff unit on its own (one aura,
-- one curse, one enemy-mod group, one PlayerMods line, and for the support's
-- gear/tree "extraAura" one entry per Item:/Tree: source) and reports how much
-- that unit alone changes the target's DPS / EHP.  Everything is computed by PoB.
--
-- Max support is on by default (banner planted, 10 withered stacks); pass
-- --no-max-support to use the target's own config.

local dkjson = require "dkjson"

local DEFAULT_METRICS = { "TotalDPS", "CombinedDPS", "Minion.TotalDPS", "Minion.CombinedDPS", "TotalEHP" }

-- Read a possibly-nested output key ("Minion.TotalDPS").
local function getField(output, key)
	local cur = output
	for part in key:gmatch("[^%.]+") do
		if type(cur) ~= "table" then return nil end
		cur = cur[part]
	end
	return cur
end

local function effDps(o)
	return math.max(o.TotalDPS or 0, (o.Minion and o.Minion.TotalDPS) or 0)
end

local IMP_NAME = {
	PlayerMods = "PartyMemberStats", Aura = "Aura", Curse = "Curse",
	Warcry = "Warcry Skills", Link = "Link Skills",
	EnemyMods = "EnemyMods", EnemyConditions = "EnemyConditions",
}

local MAX_SUPPORT_CONFIG = {
	bannerPlanted = true,
	multiplierWitheredStackCount = 10,
}
local MAX_CURSE_LIMIT = 10
local opts
local SKIP_BARE_CONDITION = { Chilled = true, ChilledConfig = true, Shocked = true }

-- "Watch How I Do It": allies gain added attack damage = 25% of the support's
-- main-hand weapon damage. Exported as the player-only GainMainHandDmgFromParent
-- flag, so add the flat value to the player and to minions (MinionModifier).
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
	-- Same shape as Kraken Blow's FireMin/Max: PhysicalMin/Max BASE (no keyword restriction).
	local mnMod = modLib.createMod("PhysicalMin", "BASE", mn, nil, ModFlag.Attack, 0)
	mnMod.source = "Watch How I Do It"
	ml:AddMod(mnMod)
	local mxMod = modLib.createMod("PhysicalMax", "BASE", mx, nil, ModFlag.Attack, 0)
	mxMod.source = "Watch How I Do It"
	ml:AddMod(mxMod)
end

local function parseArgs(argv)
	local opts = { metrics = {}, indent = false, maxSupport = true, fixParentStats = false, fixPartyConditions = false, replaceCurses = false, fixAllyWeaponBuffs = true, enemy = "Boss", enemyLevel = 82, enemyRes = {}, config = {} }
	local i = 1
	while i <= #argv do
		local a = argv[i]
		if a == "--metric" then
			opts.metrics[#opts.metrics + 1] = argv[i + 1]; i = i + 2
		elseif a == "--indent" then
			opts.indent = true; i = i + 1
		elseif a == "--no-max-support" then
			opts.maxSupport = false; i = i + 1
		elseif a == "--fix-parent-stats" then
			opts.fixParentStats = true; i = i + 1
		elseif a == "--fix-party-conditions" then
			opts.fixPartyConditions = true; i = i + 1
		elseif a == "--replace-curses" then
			opts.replaceCurses = true; i = i + 1
		elseif a == "--fix-ally-weapon-buffs" then
			opts.fixAllyWeaponBuffs = true; i = i + 1
		elseif a == "--no-fix-ally-weapon-buffs" then
			opts.fixAllyWeaponBuffs = false; i = i + 1
		elseif a == "--config" then
			local k, v = argv[i + 1]:match("^([%w_]+)=(.*)$")
			if k then opts.config[k] = tonumber(v) or v end
			i = i + 2
		elseif a == "--enemy" then
			opts.enemy = argv[i + 1]; i = i + 2
		elseif a == "--enemy-level" then
			opts.enemyLevel = tonumber(argv[i + 1]); i = i + 2
		elseif a == "--enemy-res" then
			local t, v = argv[i + 1]:match("^([%a]+)=([%-%d%.]+)$")
			if t then opts.enemyRes[t:lower()] = tonumber(v) end
			i = i + 2
		elseif a == "--main-skill" then
			opts.mainSkill = argv[i + 1]; i = i + 2
		else
			if not opts.target then opts.target = a
			elseif not opts.support then opts.support = a
			end
			i = i + 1
		end
	end
	if not opts.target or not opts.support then
		io.stderr:write("party_breakdown.lua: need <target.xml> <support.xml>\n"); os.exit(2)
	end
	if #opts.metrics == 0 then opts.metrics = DEFAULT_METRICS end
	return opts
end

local function readFile(p)
	local fh, err = io.open(p, "rb")
	if not fh then error("cannot read '" .. p .. "': " .. tostring(err)) end
	local d = fh:read("*a"); fh:close(); return d
end

local function pick(output, metrics)
	local row, missing = {}, {}
	for _, key in ipairs(metrics) do
		local value = getField(output, key)
		if value == nil then missing[#missing + 1] = key else row[key] = value end
	end
	return row, missing
end

local function ratio(value, base)
	if type(value) ~= "number" or type(base) ~= "number" or base == 0 then return nil end
	return value / base - 1
end

local function applyMaxSupportConfig()
	for key, value in pairs(MAX_SUPPORT_CONFIG) do build.configTab.input[key] = value end
	build.configTab:BuildModList()
	build.configTab.modList:NewMod("EnemyCurseLimit", "BASE", MAX_CURSE_LIMIT, "PartySupport")
end

local ENEMY_RES_VAR = { fire = "enemyFireResist", cold = "enemyColdResist", lightning = "enemyLightningResist", chaos = "enemyChaosResist" }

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
	return { isBoss = inp.enemyIsBoss or "Boss", level = eff("enemyLevel"), fireResist = eff("enemyFireResist"), coldResist = eff("enemyColdResist"), lightningResist = eff("enemyLightningResist"), chaosResist = eff("enemyChaosResist") }
end

local function findSkillGroup(skillName)
	local list = build.skillsTab.socketGroupList
	local fallback
	for i, grp in ipairs(list) do
		local first = grp.gemList and grp.gemList[1]
		local firstNm = first and (first.nameSpec or (first.grantedEffect and first.grantedEffect.name))
		if firstNm == skillName then return i end
		local mainIdx = grp.mainActiveSkill or 1
		local mainGem = grp.gemList and grp.gemList[mainIdx]
		local mainNm = mainGem and (mainGem.nameSpec or (mainGem.grantedEffect and mainGem.grantedEffect.name))
		if mainNm == skillName and not fallback then fallback = i end
	end
	return fallback
end

local function setMainSkill(skillName)
	local idx = findSkillGroup(skillName)
	if idx then build.mainSocketGroup = idx end
	return idx
end

-- Try every socket group and keep the one with the highest TotalDPS.
local function pickMaxDpsSkill()
	local n = #build.skillsTab.socketGroupList
	local bestIdx, bestDps = 1, -1
	for i = 1, n do
		build.mainSocketGroup = i
		build.calcsTab:BuildOutput()
		local dps = effDps(build.calcsTab.mainOutput)
		if dps > bestDps then bestDps = dps; bestIdx = i end
	end
	build.mainSocketGroup = bestIdx
	build.calcsTab:BuildOutput()
	return bestIdx
end

local function fmtMods(modList)
	local t = {}
	for _, mod in ipairs(modList) do t[#t + 1] = modLib.formatSourceMod(mod) end
	return t
end

-- Replace `PerStat ... actor=parent` mods with a flat value from the support's
-- own stats (the Party-tab text import drops the parent-actor link). See
-- docs/agents/pob-party-limitations.md.
local function flattenParentStatMods(buffExports, supportOutput)
	local function fixMod(mod)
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
	local function fixList(modList)
		if modList then for _, mod in ipairs(modList) do fixMod(mod) end end
	end
	local function fixBuffMap(map)
		if not map then return end
		for _, data in pairs(map) do
			if type(data) == "table" then
				if data.modList then fixList(data.modList) end
				if data.MultiStat then
					for _, mod in ipairs(data) do fixMod(mod) end
				elseif data.name then fixMod(data) end
			end
		end
	end
	if buffExports.Aura then
		for name, data in pairs(buffExports.Aura) do
			if name == "otherEffects" then
				for _, inner in pairs(data) do fixList(inner.modList) end
			elseif name == "Vaal" then
				for _, inner in pairs(data) do fixList(inner.modList) end
			elseif type(data) == "table" and data.modList then fixList(data.modList) end
		end
	end
	fixBuffMap(buffExports.Curse)
	fixBuffMap(buffExports.Warcry)
	fixBuffMap(buffExports.Link)
	fixBuffMap(buffExports.EnemyMods)
end

-- Turn the raw buffExports table into a flat list of independent units.
-- A unit may carry extra nodes (e.g. a mod plus the condition it needs) so that
-- cross-unit dependencies (Unholy Might + Blackened Heart, Malice + its
-- ApplyCriticalWeakness condition) show their real combined value.
local function buildUnits(be)
	local units = {}
	local function add(type, label, text, extra)
		units[#units + 1] = { type = type, label = label, text = text, extra = extra }
	end

	local mergeMalice = be.EnemyMods and be.EnemyMods["SelfCritChance"] ~= nil

	if be.PlayerMods then
		for line in pairs(be.PlayerMods) do add("PlayerMods", line, line) end
	end
	if be.EnemyConditions then
		for cond in pairs(be.EnemyConditions) do
			-- ApplyCriticalWeakness is folded into the Malice unit below.
			-- Chilled/ChilledConfig/Shocked crash the chill/shock multiplier update
			-- (output["CurrentChill"] is nil for this build), so skip them.
			if not (mergeMalice and cond == "Condition:ApplyCriticalWeakness")
				and not SKIP_BARE_CONDITION[cond:gsub("^Condition:", "")] then
				add("EnemyConditions", cond, cond)
			end
		end
	end
	if be.EnemyMods then
		for name, data in pairs(be.EnemyMods) do
			-- Chill's ActionSpeed / Multiplier:ChillEffect crash the chill multiplier
			-- update (output["CurrentChill"] is nil for this build), so skip them.
			if name ~= "ActionSpeed" and name ~= "Multiplier:ChillEffect" then
				local lines = {}
				if type(data) == "table" and data.MultiStat then
					for _, mod in ipairs(data) do lines[#lines + 1] = modLib.formatSourceMod(mod) end
				else
					lines[#lines + 1] = modLib.formatSourceMod(data)
				end
				local text = name .. "\n" .. table.concat(lines, "\n")
				if mergeMalice and name == "SelfCritChance" then
					add("EnemyMods", "Malice (Critical Weakness)", text,
						{ { type = "EnemyConditions", text = "Condition:ApplyCriticalWeakness" } })
				else
					add("EnemyMods", name, text)
				end
			end
		end
	end
	if be.Curse then
		local limit = be.CurseLimit or 1
		for name, data in pairs(be.Curse) do
			local text = "--- Curse Limit ---\n" .. tostring(limit) .. "\n" .. name .. "\n" ..
				tostring(data.effectMult * 100) .. "\n" .. tostring(data.isMark and "true" or "false") .. "\n" ..
				table.concat(fmtMods(data.modList), "\n") .. "\n---"
			add("Curse", name, text)
		end
	end
	if be.Warcry then
		for name, data in pairs(be.Warcry) do
			add("Warcry", name, name .. "\n" .. tostring(data.effectMult * 100) .. "\n" .. table.concat(fmtMods(data.modList), "\n") .. "\n---")
		end
	end
	if be.Link then
		for name, data in pairs(be.Link) do
			add("Link", name, name .. "\n" .. tostring(data.effectMult * 100) .. "\n" .. table.concat(fmtMods(data.modList), "\n") .. "\n---")
		end
	end
	if be.Aura then
		for name, data in pairs(be.Aura) do
			if name == "extraAura" then
				-- Split by source (Item: / Tree: / Skill:), but keep the Unholy Might
				-- keystone and Blackened Heart magnitude together (they only work as a pair).
				local bySrc, order, unholy = {}, {}, {}
				for _, mod in ipairs(data.modList) do
					local src = mod.source or "?"
					if mod.name and tostring(mod.name):find("UnholyMight") then
						unholy[#unholy + 1] = mod
					else
						if not bySrc[src] then bySrc[src] = {}; order[#order + 1] = src end
						bySrc[src][#bySrc[src] + 1] = mod
					end
				end
				if #unholy > 0 then
					local lines = {}
					for _, mod in ipairs(unholy) do lines[#lines + 1] = modLib.formatSourceMod(mod) end
					add("Aura", "Unholy Might (+Blackened Heart)", "extraAura\n" .. table.concat(lines, "\n") .. "\n---")
				end
				for _, src in ipairs(order) do
					local lines = {}
					for _, mod in ipairs(bySrc[src]) do lines[#lines + 1] = modLib.formatSourceMod(mod) end
					add("Aura", "extraAura: " .. src, "extraAura\n" .. table.concat(lines, "\n") .. "\n---")
				end
			elseif name == "otherEffects" then
				for inner, innerData in pairs(data) do
					local lines = {}
					for _, mod in ipairs(innerData.modList) do
						lines[#lines + 1] = inner .. "|" .. tostring(innerData.effectMult * 100) .. "|" .. modLib.formatSourceMod(mod)
					end
					add("Aura", "otherEffects: " .. inner, "otherEffects\n" .. table.concat(lines, "\n") .. "\n---")
				end
			elseif name == "Vaal" then
				for inner, innerData in pairs(data) do
					add("Aura", "Vaal " .. inner, "Vaal" .. inner .. "\n" .. tostring(innerData.effectMult * 100) .. "\n" .. table.concat(fmtMods(innerData.modList), "\n") .. "\n---")
				end
			else
				add("Aura", name, name .. "\n" .. tostring(data.effectMult * 100) .. "\n" .. table.concat(fmtMods(data.modList), "\n") .. "\n---")
			end
		end
	end

	-- Chaos enabler: extraAura mods that grant the target chaos damage
	-- (Kalandra's Touch / Evergrasping DamageGainAsChaos, or Unholy Might).
	-- Wither (ChaosDamageTaken) and Despair (-chaos res) only do anything if the
	-- target actually deals chaos, so bundle the enabler into those units.
	local chaosMods = {}
	if be.Aura and be.Aura.extraAura and be.Aura.extraAura.modList then
		for _, mod in ipairs(be.Aura.extraAura.modList) do
			local n = tostring(mod.name or "")
			if n:find("DamageGainAsChaos") or n:find("UnholyMight") then
				chaosMods[#chaosMods + 1] = modLib.formatSourceMod(mod)
			end
		end
	end
	if #chaosMods > 0 then
		local chaosText = "extraAura\n" .. table.concat(chaosMods, "\n") .. "\n---"
		for _, u in ipairs(units) do
			if (u.type == "EnemyMods" and u.label == "ChaosDamageTaken")
				or (u.type == "Curse" and u.label == "Despair") then
				u.extra = u.extra or {}
				u.extra[#u.extra + 1] = { type = "Aura", text = chaosText }
			end
		end
	end
	return units
end

local function disableTargetCurse(curseName)
	for _, grp in ipairs(build.skillsTab.socketGroupList) do
		for _, gem in ipairs(grp.gemList or {}) do
			local nm = gem.nameSpec or (gem.grantedEffect and gem.grantedEffect.name)
			if nm == curseName then gem.enabled = false; return true end
		end
	end
	return false
end

local function applyOne(type, text)
	local imp = IMP_NAME[type]
	build.partyTab:Load({ attrib = {}, { elem = "ImportedBuffs", attrib = { name = imp }, [1] = text } }, "support")
	if opts.fixPartyConditions and type == "EnemyConditions" then
		for cond in text:gmatch("Condition:([^\n]+)") do
			if not SKIP_BARE_CONDITION[cond] then
				build.partyTab.enemyModList:NewMod("Condition:" .. cond, "FLAG", true, "PartyFix")
			end
		end
	end
end

local function applyUnitNodes(unit)
	if opts.replaceCurses and unit.type == "Curse" then
		disableTargetCurse(unit.label)
	end
	applyOne(unit.type, unit.text)
	if unit.extra then
		for _, node in ipairs(unit.extra) do applyOne(node.type, node.text) end
	end
end

-- Snapshot of every gem's original enabled state, so resetParty can undo a
-- replace-curses disable between units.
local gemState = {}
local function snapshotGems()
	gemState = {}
	for _, grp in ipairs(build.skillsTab.socketGroupList) do
		for _, gem in ipairs(grp.gemList or {}) do gemState[gem] = gem.enabled end
	end
end

-- Wipe the party state in place so the next unit starts from a clean target
-- without paying for a full build reload (the expensive part before).
local function resetParty()
	for gem, en in pairs(gemState) do gem.enabled = en end
	local actor = { Aura = {}, Curse = {}, Warcry = {}, Link = {}, modDB = new("ModDB"):ModDB(), output = {} }
	actor.modDB.actor = actor
	build.partyTab.actor = actor
	build.partyTab.enemyModList = new("ModList"):ModList()
end

opts = parseArgs({ ... })
local targetXML = readFile(opts.target)
local supportXML = readFile(opts.support)

-- Support's exported buff table first (as plain text units, build-independent).
loadBuildFromXML(supportXML, opts.support)
build.partyTab.enableExportBuffs = true
build.calcsTab:BuildOutput()
if opts.fixParentStats then
	flattenParentStatMods(build.partyTab.buffExports, build.calcsTab.mainOutput)
end
if opts.fixAllyWeaponBuffs then
	applyAllyWeaponBuffsFix(build.partyTab.buffExports)
end
local units = buildUnits(build.partyTab.buffExports)

-- Load the target once; only the party is reset between units.
newBuild()
loadBuildFromXML(targetXML, opts.target)
applyEnemyConfig()
if opts.maxSupport then applyMaxSupportConfig() end
local mainGroupIdx
if opts.mainSkill then
	mainGroupIdx = setMainSkill(opts.mainSkill)
	if not mainGroupIdx then io.stderr:write(("main skill '%s' not found\n"):format(opts.mainSkill)) end
	build.calcsTab:BuildOutput()
else
	mainGroupIdx = pickMaxDpsSkill()
end
snapshotGems()
local base = pick(build.calcsTab.mainOutput, opts.metrics)

-- Isolated per-unit: each unit applied on its own, delta vs no-support baseline.
local results = {}
for _, unit in ipairs(units) do
	resetParty()
	local ok, err = xpcall(function()
		applyUnitNodes(unit)
		build.buildFlag = true
		build.calcsTab:BuildOutput()
	end, function(m) return debug.traceback(m, 2) end)
	if not ok then
		results[#results + 1] = { type = unit.type, label = unit.label, error = tostring(err) }
	else
		local row = pick(build.calcsTab.mainOutput, opts.metrics)
		local deltas = {}
		for k, v in pairs(row) do deltas[k] = ratio(v, base[k]) end
		results[#results + 1] = { type = unit.type, label = unit.label, metrics = row, delta = deltas }
	end
end

io.write(dkjson.encode({
	target = opts.target,
	support = opts.support,
	mainSkill = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
		and build.calcsTab.mainEnv.player.mainSkill.activeEffect
		and build.calcsTab.mainEnv.player.mainSkill.activeEffect.grantedEffect.name or opts.mainSkill,
	mainSkillAuto = opts.mainSkill == nil,
	mainSocketGroup = mainGroupIdx,
	maxSupport = opts.maxSupport,
	fixParentStats = opts.fixParentStats,
	fixPartyConditions = opts.fixPartyConditions,
	fixAllyWeaponBuffs = opts.fixAllyWeaponBuffs,
	enemy = enemyReport(),
	base = base,
	units = results,
}, { indent = opts.indent and "  " or nil }) .. "\n")