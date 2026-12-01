-- Path of Building headless probe.
--
-- Loads a build, then re-runs the calculation once per candidate item and
-- reports the metric deltas.  Everything is computed by PoB itself; this script
-- only reads `output` and does arithmetic on it.
--
-- Usage (from the repository's `src/` directory):
--
--   luajit ../tools/pob/boot.lua ../tools/pob/probe.lua <build.xml> \
--       [--item <raw-item.txt>]... [--slot <slot name>] \
--       [--full-dps] [--metric <output key>]... [--indent]
--
-- Prints one JSON object on stdout.  Diagnostics go to stderr, so stdout stays
-- machine-readable.
--
-- Notes:
--   * The reference DPS comes from `calcBase` (the CALCULATOR pass), not from
--     `mainOutput`, so every delta is measured against the same baseline.
--   * Candidate items are injected with `repSlotName`/`repItem`, the same
--     override the Items tab uses for its comparison tooltip.  The build is
--     never mutated, so there is nothing to roll back.
--   * `Item:GetPrimarySlot()` decides the slot, so a weapon always lands in
--     "Weapon 1" and a quiver in "Weapon 2".  Override with --slot if needed.

local dkjson = require "dkjson"

local DEFAULT_METRICS = {
	"TotalDPS", "TotalDot", "TotalDotDPS", "WithDotDPS", "CombinedDPS",
	"FullDPS", "SkillDPS",
	"TotalEHP", "Life", "EnergyShield", "Ward",
	"Armour", "Evasion", "FireMaximumHitTaken", "ColdMaximumHitTaken",
	"LightningMaximumHitTaken", "ChaosMaximumHitTaken",
	"PhysicalMaximumHitTaken", "EHPSurvivalTime",
}

local function parseArgs(argv)
	local opts = { items = {}, metrics = {}, fullDps = false, indent = false, slot = nil }
	local i = 1
	while i <= #argv do
		local a = argv[i]
		if a == "--item" then
			opts.items[#opts.items + 1] = argv[i + 1]
			i = i + 2
		elseif a == "--slot" then
			opts.slot = argv[i + 1]
			i = i + 2
		elseif a == "--metric" then
			opts.metrics[#opts.metrics + 1] = argv[i + 1]
			i = i + 2
		elseif a == "--full-dps" then
			opts.fullDps = true
			i = i + 1
		elseif a == "--indent" then
			opts.indent = true
			i = i + 1
		else
			opts.build = a
			i = i + 1
		end
	end
	if not opts.build then
		io.stderr:write("probe.lua: missing <build.xml>\n")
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

-- Pick the fields we can actually read, so a typo in --metric is visible
-- instead of silently producing nulls.
local function pick(output, metrics)
	local row, missing = {}, {}
	for _, key in ipairs(metrics) do
		local value = output[key]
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

local opts = parseArgs({ ... })

newBuild()
local xml = readFile(opts.build)
loadBuildFromXML(xml, opts.build)

-- Passive tree sanity: how many nodes the file declares vs how many PoB
-- actually allocated.  A gap means allocations were dropped (usually a tree
-- version change), which silently deflates every number below.
local declared = 0
for count in xml:gmatch('<Spec [^>]*nodes="([%d,]+)"') do
	for _ in count:gmatch("%d+") do
		declared = declared + 1
	end
end
local allocated = 0
for _ in pairs(build.spec.allocNodes) do
	allocated = allocated + 1
end

local calcFunc, calcBase = build.calcsTab:GetMiscCalculator()
local base = pick(calcBase, opts.metrics)

local results = {}
for _, path in ipairs(opts.items) do
	local item = new("Item"):Item(readFile(path))
	item:BuildModList()
	local slot = opts.slot or item:GetPrimarySlot()
	local ok, out = xpcall(function()
		return calcFunc({ repSlotName = slot, repItem = item }, opts.fullDps)
	end, function(msg)
		return debug.traceback(msg, 2)
	end)
	if not ok then
		io.stderr:write(("item '%s' failed: %s\n"):format(path, tostring(out)))
		results[#results + 1] = { item = path, slot = slot, error = tostring(out) }
	else
		local row = pick(out, opts.metrics)
		local deltas = {}
		for key, value in pairs(row) do
			deltas[key] = ratio(value, base[key])
		end
		results[#results + 1] = {
			item = path,
			name = item.name,
			base = item.baseName,
			slot = slot,
			metrics = row,
			delta = deltas,
		}
	end
end

local report = {
	build = opts.build,
	class = build.spec.curClassName,
	ascendancy = build.spec.curAscendClassId and build.spec.curAscendClassName or nil,
	level = build.characterLevel,
	mainSkill = build.calcsTab.mainEnv and build.calcsTab.mainEnv.player.mainSkill
		and build.calcsTab.mainEnv.player.mainSkill.activeEffect
		and build.calcsTab.mainEnv.player.mainSkill.activeEffect.grantedEffect.name or nil,
	tree = {
		version = build.spec.treeVersion,
		latest = latestTreeVersion,
		targetVersion = build.targetVersion,
		declaredNodes = declared,
		allocatedNodes = allocated,
		showConvert = build.treeTab.showConvert,
	},
	config = build.configTab.input,
	base = base,
	items = results,
}

io.write(dkjson.encode(report, { indent = opts.indent and "  " or nil }) .. "\n")