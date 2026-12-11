-- Headless runner for the GGPK data exporters (src/Export/Scripts/*),
-- normally run inside the Dat View GUI. Replicates the Dat View host
-- environment (dat(), getFile(), main.ggpk, printf, processTemplateFile,
-- NewFileSearch) on top of the booted main app, with the extracted GGPK
-- cache in src/Export/ggpk/ as the data source (extract refreshed with
-- bun_extract_file first, Ctrl+F5 equivalent -- see README in that dir).
--
-- Usage:
--   tools/pob/pob.sh tools/pob/export_data.lua [script ...]
--
-- With no arguments runs all data scripts (passivetree* excluded: the
-- 1.0 tree comes from the GGG JSON export, not GGPK). statdesc runs
-- first, like Dat View's Run All. Each script runs under pcall; failures
-- are reported and do not stop the remaining scripts. Outputs land in
-- src/Data/ exactly as in Dat View (paths are redirected accordingly).
--
-- POE2_STEAM_DIR env var overrides the Steam install path used for
-- on-demand extraction (main.ggpk:ExtractList).

local STEAM_DIR = os.getenv("POE2_STEAM_DIR") or "C:/Program Files (x86)/Steam/steamapps/common/Path of Exile 2"

printf = function(...)
	print(string.format(...))
end

-- Dat View runs with cwd=src/Export; headless boot has cwd=src/. Redirect
-- the Export-relative paths the scripts use to their src/-relative forms.
local function redir(p)
	if type(p) ~= "string" then
		return p
	end
	local q = p:gsub("\\", "/")
	local function strip(pre)
		if q:sub(1, #pre) == pre then
			return q:sub(#pre + 1)
		end
	end
	local r = strip("../Data/")
	if r then return "Data/" .. r end
	r = strip("../Export/")
	if r then return "Export/" .. r end
	r = strip("Scripts/")
	if r then return "Export/Scripts/" .. r end
	r = strip("Tree/")
	if r then return "Export/Tree/" .. r end
	for _, d in ipairs({ "Bases/", "Minions/", "Skills/", "Enemies/", "Uniques/" }) do
		r = strip(d)
		if r then return "Export/" .. q end
	end
	r = strip("ggpk/")
	if r then return "Export/ggpk/" .. r end
	r = strip("./")
	if r then return redir(r) end
	return p
end

local realOpen = io.open
io.open = function(p, mode)
	return realOpen(redir(p), mode)
end
local realLines = io.lines
io.lines = function(p, ...)
	local it, state, ctrl = realLines(redir(p), ...)
	return function()
		local line = it(state, ctrl)
		if line then
			-- Windows text mode (Dat View) strips CRLF; Cygwin Lua keeps \r
			return (line:gsub("\r$", ""))
		end
	end
end
local realDofile = dofile
dofile = function(p)
	if p == "statdesc.lua" then
		return realDofile("Export/statdesc.lua")
	end
	return realDofile(redir(p))
end
local realLoadModule = LoadModule
LoadModule = function(p, ...)
	local q = tostring(p):gsub("\\", "/")
	if q:sub(1, 8) == "Scripts/" or q:sub(1, 5) == "Tree/" then
		return realLoadModule("Export/" .. q, ...)
	end
	if q:sub(1, 3) == "../" then
		-- Export-relative parent path (e.g. ../Modules/Utils): cwd is src/
		return realLoadModule(q:sub(4), ...)
	end
	return realLoadModule(p, ...)
end
GetWorkDir = function()
	return "Export"
end
-- Headless stub PLoadModule throws on missing files; the GUI host returns
-- (errMsg) instead, which export scripts rely on for fallback paths.
local realPLoadModule = PLoadModule
PLoadModule = function(modName, ...)
	local q = tostring(modName):gsub("\\", "/")
	if q:sub(1, 3) == "../" then
		q = q:sub(4)
	end
	if q:sub(1, 8) == "Scripts/" then
		q = "Export/" .. q
	end
	local ok, a, b = pcall(realPLoadModule, q, ...)
	if not ok then
		return tostring(a)
	end
	return a, b
end

-- main.ggpk shim (Extraction on demand into the cache, like Dat View)
local txtCache = { }
local ggpk = { oozPath = "Export/ggpk/", path = STEAM_DIR, txt = txtCache, ot = { } }
function ggpk:ExtractList(list, cache, useRegex)
	local manifest = "Export/ggpk/_extract_list.txt"
	local f = assert(io.open(manifest, "w"))
	local any = false
	for _, fname in ipairs(list) do
		if not cache[fname] then
			cache[fname] = true
			f:write(fname:lower(), "\n")
			any = true
		end
	end
	f:close()
	if any then
		local cmd = string.format('"Export/ggpk/bun_extract_file.exe" extract-files %s "%s" "Export/ggpk" < "%s"',
			useRegex and "--regex" or "", STEAM_DIR, manifest)
		-- bun_extract_file resolves the dest dir relative to cwd (src/)
		local ok = os.execute(cmd)
		if not ok then
			print("ExtractList: bun_extract_file failed")
		end
	end
	os.remove(manifest)
end
main.ggpk = ggpk

function getFile(name)
	name = name:lower()
	if txtCache[name] then
		return txtCache[name]
	end
	local f = io.open("Export/ggpk/" .. name, "rb")
	if not f then
		-- on-demand extraction, like Dat View's ggpk access for files that
		-- are not in the Ctrl+F5 list (e.g. new .it templates in 1.0)
		local cmd = string.format('"Export/ggpk/bun_extract_file.exe" extract-files "%s" "Export/ggpk" "%s"',
			STEAM_DIR, name)
		os.execute(cmd)
		f = io.open("Export/ggpk/" .. name, "rb")
	end
	if f then
		local content = f:read("*a")
		f:close()
		txtCache[name] = content
		return content
	end
	printf("Cannot Find File: Export/ggpk/" .. name)
	return nil
end

-- io.popen under the Cygwin-built LuaJIT goes through sh, where `dir` is
-- coreutils; force cmd.exe for directory listings (NewFileSearch, scandir)
local realPopen = io.popen
io.popen = function(cmd, mode)
	if type(cmd) == "string" and cmd:sub(1, 4) == "dir " then
		cmd = "cmd /c " .. cmd
	end
	return realPopen(cmd, mode)
end

-- copied from Dat View Main.lua (processTemplateFile)
function processTemplateFile(name, inDir, outDir, directiveTable)
	local state = { }
	local out = io.open(outDir .. name .. ".lua", "w")
	out:write("-- This file is automatically generated, do not edit!\n")
	for line in io.lines(inDir .. name .. ".txt") do
		-- Cygwin LuaJIT io.lines keeps the \r of CRLF templates (Windows
		-- text mode in Dat View strips it); strip it to match.
		line = line:gsub("\r$", "")
		local spec, args = line:match("#(%a+) ?(.*)")
		if spec then
			if directiveTable[spec] then
				directiveTable[spec](state, args, out)
			else
				printf("Unknown directive '%s'", spec)
			end
		else
			if line:match("^%-%-") or line:match("^local") or line == "" then
				out:write(line, "\n")
			elseif line:match("^legacy") then
				out:write("\t" .. line, ",\n")
			else
				out:write("\t\t\t" .. line, "\n")
			end
		end
	end
	out:close()
end

-- dat() backed by the extracted cache, mirroring Dat View's Dat64File load
main.datSpecs = dofile("Export/spec.lua")
dofile("Export/Classes/Dat64File.lua")
local datCache = { }
main.datFileByName = { }
local function loadDat(name)
	name = name:lower()
	if datCache[name] then
		return datCache[name]
	end
	local path = "Export/ggpk/Data/Balance/" .. name .. ".datc64"
	local f = io.open(path, "rb")
	if not f then
		error("dat not found: " .. name .. " (" .. path .. ")")
	end
	local df = new("Dat64File"):Dat64File(name, f:read("*a"))
	f:close()
	datCache[name] = df
	main.datFileByName[name] = df
	return df
end
function dat(name)
	return loadDat(name)
end
-- Preload every extracted table so cross-table Key/Enum references resolve
-- (Dat64File.ReadValue indexes main.datFileByName[refTo]).
do
	local pf = io.popen('dir /b "Export\\ggpk\\Data\\Balance\\*.datc64"')
	if pf then
		for line in pf:lines() do
			local fname = line:gsub("\r$", ""):lower()
			local ok, err = pcall(loadDat, fname:gsub("%.datc64$", ""))
			if not ok then
				print("preload failed for " .. fname .. ": " .. tostring(err))
			end
		end
		pf:close()
	end
	-- Tables removed in 1.0 (e.g. ModDomains) are still referenced by Enum/Key
	-- columns in other tables. Dat64File.ReadValue returns nil for the whole
	-- cell when the target table is missing, which silently empties exports
	-- that compare raw enum indices (mods.lua Domain checks). Register stubs
	-- so Enum cells fall back to their numeric value.
	for _, spec in pairs(main.datSpecs) do
		if type(spec) == "table" then
			for _, col in ipairs(spec) do
				local rt = col.refTo and col.refTo:lower()
				if rt and rt ~= "" and not main.datFileByName[rt] then
					main.datFileByName[rt] = {
						name = rt,
						rowCount = 0,
						rowCache = setmetatable({ }, { __index = function() return nil end }),
					}
				end
			end
		end
	end
end

-- NewFileSearch shim (headless stub is empty): dir /b listing + glob filter
function NewFileSearch(spec, findDirectories)
	local dir, pat = tostring(spec):gsub("\\", "/"):match("^(.+)/([^/]+)$")
	if not dir then
		return nil
	end
	dir = redir(dir)
	local lp = pat:gsub("([^%w])", "%%%1"):gsub("%*", ".*")
	local items = { }
	local pf = io.popen(string.format('dir /b "%s"', dir))
	if not pf then
		return nil
	end
	for line in pf:lines() do
		line = line:gsub("\r$", "")
		if line:match("^" .. lp .. "$") then
			items[#items + 1] = line
		end
	end
	pf:close()
	table.sort(items)
	if #items == 0 then
		return nil
	end
	local handle = { files = items, idx = 1 }
	function handle:GetFileName()
		return self.files[self.idx]
	end
	function handle:NextFile()
		if self.idx < #self.files then
			self.idx = self.idx + 1
			return true
		end
	end
	return handle
end

-- stat description library (loadStatFile/describeStats/...)
dofile("Export/statdesc.lua")

local EXCLUDE = {
	passivetree = true,
	passivetree_ggg = true,
}
local DEFAULT_ORDER = {
	"statdesc",
	"assets", "bases", "bossData", "buildplanner", "costs", "enums", "essence",
	"flavourText", "legionPassives", "minions", "miscdata", "mods", "modScalability",
	"pantheons", "skillGemList", "skills", "soulcores", "spectreList",
	"spectreSkillCheck", "uModsToText", "worldAreas",
}

local requested = { ... }
local runList = {}
if #requested > 0 then
	runList = requested
else
	runList = DEFAULT_ORDER
end

local failures = { }
for _, scriptName in ipairs(runList) do
	if EXCLUDE[scriptName] then
		print("SKIP " .. scriptName .. " (excluded)")
	else
		print("RUN " .. scriptName)
		local chunk, err = loadfile("Export/Scripts/" .. scriptName .. ".lua")
		if not chunk then
			failures[#failures + 1] = scriptName .. ": load: " .. tostring(err)
			print("FAIL " .. scriptName .. ": " .. tostring(err))
		else
			local ok, runErr = pcall(chunk)
			if ok then
				print("OK " .. scriptName)
			else
				failures[#failures + 1] = scriptName .. ": " .. tostring(runErr)
				print("FAIL " .. scriptName .. ": " .. tostring(runErr))
			end
		end
	end
end

if #failures > 0 then
	print("export_data: " .. #failures .. " script(s) failed:")
	for _, f in ipairs(failures) do
		print("  " .. f)
	end
	os.exit(1)
end
print("export_data: all scripts OK")
