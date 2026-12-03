-- Dump what a support build exports (the "Export Support" payload).
--
-- Usage (from the repository's `src/` directory):
--   luajit ../tools/pob/boot.lua ../tools/pob/party_dump.lua <support.xml>
--
-- Loads the support, forces `enableExportBuffs`, rebuilds, and prints the text
-- that the Party tab's "Export Support" checkbox would write into the XML, one
-- section per buff type.  Useful for inspecting exactly what a support gives
-- (auras, curses, warcries, links, party-member stats, enemy conditions/mods).

local path = ...
if not path then
	io.stderr:write("party_dump.lua: missing <support.xml>\n")
	os.exit(2)
end

local function readFile(p)
	local fh, err = io.open(p, "rb")
	if not fh then error("cannot read '" .. p .. "': " .. tostring(err)) end
	local d = fh:read("*a"); fh:close(); return d
end

newBuild()
loadBuildFromXML(readFile(path), path)
build.partyTab.enableExportBuffs = true
build.calcsTab:BuildOutput()

local order = { "PlayerMods", "Aura", "Curse", "Warcry", "Link", "EnemyConditions", "EnemyMods" }
for _, exp in ipairs(order) do
	local text = build.partyTab:exportBuffs(exp)
	io.stdout:write("===== " .. exp .. " =====\n")
	if text and text ~= "" then
		io.stdout:write(text .. "\n")
	else
		io.stdout:write("(empty)\n")
	end
	io.stdout:write("\n")
end