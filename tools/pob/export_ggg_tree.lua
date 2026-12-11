-- Headless runner for the GGG-JSON passive tree exporter
-- (src/Export/Scripts/passivetree_ggg.lua), normally run inside the Dat View
-- GUI. The script only needs one GGPK table -- Ascendancy (for distanceTree)
-- -- plus a few Dat View host functions, so shim those on top of the booted
-- main app and run it directly:
--
--   1. Clone https://github.com/grindinggear/poe2-skilltree-export and copy
--      its data.json + assets/ into src/TreeData/ (inputs, not committed).
--   2. Make sure src/TreeData/<version>/ exists (script writes tree.lua and
--      copies atlas images there; orbit-line PNGs are copied from the
--      previous tree version by hand).
--   3. Extract Ascendancy.datc64 into src/Export/ggpk/Data/Balance/
--      (bun_extract_file, Ctrl+F5 in Dat View does this too).
--   4. tools/pob/pob.sh tools/pob/export_ggg_tree.lua
--
-- Generted output: src/TreeData/<version>/tree.lua (+ atlas images).

-- Dat View host shims (cwd is src/ under pob.sh)
GetWorkDir = function()
	return "Export"
end
printf = function(...)
	print(string.format(...))
end

main.datSpecs = dofile("Export/spec.lua")
dofile("Export/Classes/Dat64File.lua")
local ascRawFile = assert(io.open("Export/ggpk/Data/Balance/ascendancy.datc64", "rb"))
local ascFile = new("Dat64File"):Dat64File("ascendancy", ascRawFile:read("*a"))
ascRawFile:close()

function dat(name)
	if name == "ascendancy" then
		return ascFile
	end
	error("export_ggg_tree: unexpected dat('" .. name .. "')")
end

-- passivetree_ggg.lua does require("dkjson"); the main app keeps it global.
if dkjson then
	package.loaded["dkjson"] = dkjson
end

dofile("Export/Scripts/passivetree_ggg.lua")
print("export_ggg_tree: done")
