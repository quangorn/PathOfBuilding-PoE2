-- Path of Building headless prelude.
--
-- Usage, from the repository's `src/` directory:
--
--   luajit ../tools/pob/boot.lua <agent-script.lua> [args...]
--
-- Boots the real application (Launch.lua -> Main -> Data) against the stub
-- graphics host in `_SimpleGraphic.def.lua`, then hands control to an agent
-- script.  `build`, `newBuild()`, `loadBuildFromXML()` and `runCallback()` are
-- available to that script, exactly as in `HeadlessWrapper.lua`.
--
-- Two shims are needed because the PoB runtime DLLs are not present outside the
-- packaged application:
--
--   * `lua-utf8` is a C module (runtime/lua-utf8.dll).  Only `reverse`, `gsub`,
--     `find` and `sub` are used at load time (number formatting in Common.lua);
--     the rest is GUI text editing, which never runs headless.
--   * `lzip`/`lcurl` are only used by the updater and the trade site.

package.preload["lua-utf8"] = function()
	local utf8 = setmetatable({
		match = string.match,
		next = function() return nil end,
	}, { __index = string })
	return utf8
end

-- PoB writes its diagnostics through `print` (ConPrintf calls it), so route them
-- to stderr and keep stdout reserved for the agent script's own output.
print = function(...)
	local n = select("#", ...)
	local parts = { }
	for i = 1, n do
		parts[i] = tostring((select(i, ...)))
	end
	io.stderr:write(table.concat(parts, "\t") .. "\n")
end

local script = arg[1]
if not script then
	io.stderr:write("usage: luajit ../tools/pob/boot.lua <script.lua> [args...]\n")
	os.exit(2)
end

-- Main.lua treats arg[1] as a build link and tries to download it, so the
-- command line is emptied before the application boots (it must stay a table:
-- Main.lua indexes `arg` unconditionally).  Agent arguments arrive through
-- POB_AGENT_ARGS (tab separated) instead.
arg = { }

local args = { }
for value in (os.getenv("POB_AGENT_ARGS") or ""):gmatch("[^\t]+") do
	args[#args + 1] = value
end

dofile("HeadlessWrapper.lua")

local chunk, err = loadfile(script)
if not chunk then
	io.stderr:write("cannot load agent script: " .. tostring(err) .. "\n")
	os.exit(1)
end

local ok, res = xpcall(function()
	return chunk(unpack(args))
end, function(msg)
	return debug.traceback(msg, 2)
end)

if not ok then
	io.stderr:write(tostring(res) .. "\n")
	os.exit(1)
end