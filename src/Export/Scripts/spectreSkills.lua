--
-- Append skill blocks to Export/Skills/spectre.txt for every spectre skill
-- that exists in game data but is not imported into PoB yet.
--
-- Generated blocks are the minimal auto-derivable form:
--   #skill <GrantedEffectId>
--   #set <GrantedEffectStatSetsId>
--   #flags <flags derived from ActiveSkill.SkillTypes>
--   #mods
--   #skillEnd
--
-- Display names, skillTypes, cast time, stat sets and levels all come from
-- the game data in skills.lua; only baseFlags have to be spelled out here.
-- The script is idempotent: skill ids already present in the template or in
-- any Data/Skills/*.lua module are skipped.
--

local TEMPLATE = "../Export/Skills/spectre.txt"

-- SkillType -> baseFlags flag (PoB skill flag names, see ModStore/CalcActiveSkill)
local flagBySkillType = {
	Attack = "attack",
	Spell = "spell",
	Melee = "melee",
	Projectile = "projectile",
	Area = "area",
	Duration = "duration",
	Chains = "chaining",
	Triggerable = "triggerable",
	Curse = "curse",
	Buff = "buff",
	Aura = "aura",
	DamageOverTime = "dot",
}

-- Build the lookup of every skill PoB already knows about
local knownSkills = { }

local function loadKnownFromModule(path)
	local f = io.open(path, "r")
	if not f then
		print("spectreSkills: cannot open " .. path)
		return
	end
	for line in f:lines() do
		local id = line:match('^skills%["(.-)"%]')
		if id then
			knownSkills[id] = true
		end
	end
	f:close()
end

local function listFiles(pattern)
	local files = { }
	local pf = io.popen('dir /b "' .. pattern .. '"')
	if pf then
		for line in pf:lines() do
			line = line:gsub("\r$", "")
			if line ~= "" then
				table.insert(files, line)
			end
		end
		pf:close()
	end
	return files
end

for _, name in ipairs(listFiles("Data\\Skills\\*.lua")) do
	if not name:match("SkillAssets") then
		loadKnownFromModule("Data/Skills/" .. name)
	end
end

-- Skill ids already present in any hand-curated template
local templateSkillIds = { }
for _, name in ipairs(listFiles("Export\\Skills\\*.txt")) do
	local f = io.open("../Export/Skills/" .. name, "r")
	if f then
		for line in f:lines() do
			local id = line:match("^#skill (%S+)")
			if id then
				templateSkillIds[id] = true
			end
		end
		f:close()
	end
end

-- Spectre skill lists from the generated Spectres.lua, restricted to the
-- spectres listed in the "New in 1.0" block of Export/Minions/Spectres.txt
local spectreSkills, spectreSkillOrder = { }, { }

local t = io.open("../Export/Minions/Spectres.txt", "r")
if not t then
	print("spectreSkills: cannot open Export/Minions/Spectres.txt")
	return
end
local inNewBlock = false
local wantedSpectres = { }
for line in t:lines() do
	if line:match("^%-%- New in 1%.0:") then
		inNewBlock = true
	elseif inNewBlock then
		local spectreId = line:match("^#spectre (%S+)")
		if spectreId then
			wantedSpectres[spectreId] = true
		elseif line:match("^%s+return minions") then
			break
		end
	end
end
t:close()

local currentSpectre
local file = io.open("../Data/Spectres.lua", "r")
if not file then
	print("spectreSkills: cannot open Data/Spectres.lua")
	return
end
local inSkillList = false
for line in file:lines() do
	local id = line:match('^minions%["(.-)"%]')
	if id then
		currentSpectre = id
		inSkillList = false
	elseif line:match("^\tskillList = {") then
		inSkillList = true
	elseif inSkillList and line:match("^\t},") then
		inSkillList = false
	elseif inSkillList and currentSpectre and wantedSpectres[currentSpectre] then
		local skillId = line:match('^\t\t"(.-)",')
		if skillId and not spectreSkills[skillId] then
			spectreSkills[skillId] = true
			table.insert(spectreSkillOrder, skillId)
		end
	end
end
file:close()

-- Build the new blocks
local blocks = { }
local generated, unknown, alreadyImported = 0, 0, 0

for _, skillId in ipairs(spectreSkillOrder) do
	if knownSkills[skillId] or templateSkillIds[skillId] then
		alreadyImported = alreadyImported + 1
	else
		local granted = dat("GrantedEffects"):GetRow("Id", skillId)
		if not granted then
			unknown = unknown + 1
		else
			local flags = { }
			if granted.ActiveSkill and granted.ActiveSkill.SkillTypes then
				for _, skillType in ipairs(granted.ActiveSkill.SkillTypes) do
					local flag = flagBySkillType[skillType.Id]
					if flag then
						table.insert(flags, flag)
					end
				end
			end
			table.sort(flags)

			local block = { "#skill " .. skillId }
			local statSet = granted.GrantedEffectStatSets
			if statSet and statSet.Id then
				table.insert(block, "#set " .. statSet.Id)
			end
			table.insert(block, "#flags " .. table.concat(flags, " "))
			table.insert(block, "#mods")
			table.insert(block, "#skillEnd")
			table.insert(block, "")

			table.insert(blocks, table.concat(block, "\n"))
			knownSkills[skillId] = true
			generated = generated + 1
		end
	end
end

if generated == 0 then
	print("spectreSkills: nothing to generate (" .. alreadyImported .. " skills already imported)")
	return
end

-- Insert before the final `end` of the template module
local f = io.open(TEMPLATE, "r")
local template = f:read("*a")
f:close()
template = template:gsub("\r\n", "\n")
-- keep any trailing whitespace clean, drop the closing `end`
template = template:gsub("%s*end%s*$", "")
if not template:match("\n$") then
	template = template .. "\n"
end
template = template .. "\n-- Imported from game data by spectreSkills.lua\n\n"
	.. table.concat(blocks, "\n") .. "\nend"
template = template:gsub("\n", "\r\n")

local out = io.open(TEMPLATE, "w")
out:write(template)
out:close()

print("spectreSkills: generated " .. generated .. " skill blocks")
print("spectreSkills: " .. alreadyImported .. " already imported, " .. unknown .. " not found in GrantedEffects")
