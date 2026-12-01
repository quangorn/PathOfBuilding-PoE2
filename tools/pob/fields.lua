-- Dump the output keys PoB actually produces, so agent code never has to guess
-- field names.  Run it once against a real build and keep the result next to
-- the agent instructions.
--
-- Usage (from the repository's `src/` directory):
--
--   luajit ../tools/pob/boot.lua ../tools/pob/fields.lua [<build.xml>] [--nested]
--
-- Without a build file an empty level-1 build is used, which is enough to
-- enumerate the field names.

local dkjson = require "dkjson"

local nested = false
local buildPath = nil
for _, a in ipairs({ ... }) do
	if a == "--nested" then
		nested = true
	else
		buildPath = a
	end
end

newBuild()
if buildPath then
	local fh = assert(io.open(buildPath, "rb"))
	local xml = fh:read("*a")
	fh:close()
	loadBuildFromXML(xml, buildPath)
end
runCallback("OnFrame")

local output = build.calcsTab.mainOutput

local keys = {}
for key, value in pairs(output) do
	keys[#keys + 1] = { key = key, type = type(value) }
end
table.sort(keys, function(a, b) return a.key < b.key end)

local report = { count = #keys, keys = keys }

if nested then
	local function dump(value)
		local out = {}
		for k, v in pairs(value) do
			out[#out + 1] = { key = k, type = type(v) }
		end
		table.sort(out, function(a, b) return a.key < b.key end)
		return out
	end
	report.nested = {}
	for _, section in ipairs({ "MainHand", "OffHand", "Minion" }) do
		if type(output[section]) == "table" then
			report.nested[section] = dump(output[section])
		end
	end
end

io.write(dkjson.encode(report, { indent = "  " }) .. "\n")