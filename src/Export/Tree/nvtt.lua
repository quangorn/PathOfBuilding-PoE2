local module = {}
local function escape_path(path)
    -- Replace '\' with '\\' first to avoid double escaping
    local escaped_path = path:gsub("\\", "\\")
    -- Replace '/' with '\\'
    escaped_path = escaped_path:gsub("/", "\\")
    return escaped_path
end
--[[
Convert DDS to PNG for the GIMP line-slicing step. Historically this needed
NVIDIA Texture Tools Exporter (nvtt_export.exe) installed and on PATH; now
a standalone DirectXTex texconv.exe shipped in ../ggpk/ is tried first
(handles BC7), falling back to nvtt_export.exe if texconv fails.
--]]
function module.ExportDDSToPng(path_base, path_for_bat, name, listOfFile, executeCommand)
	-- texconv.exe sits next to bun_extract_file.exe in src/Export/ggpk/
	local texconv = escape_path((type(GetWorkDir) == "function" and GetWorkDir() or ".") .. "/ggpk/texconv.exe")
	local shCommands = "@echo off\n"
	for _, file in ipairs(listOfFile) do
		local output = escape_path(path_base .. string.gsub(file, ".dds", ".png"))
		-- strip trailing backslash: a trailing \" would escape the closing quote
		local outputDir = output:match("^(.*\\)[^\\]*$"):gsub("\\$", "")
		local input = escape_path(path_base .. file)
		shCommands = shCommands .. string.format(
			"if not exist \"%s\" (\n\t\"%s\" -ft PNG -o \"%s\" \"%s\"\n\tif errorlevel 1 nvtt_export.exe -o \"%s\" \"%s\"\n) else (\n\techo File %s already exists\n)\n",
			output,
			texconv,
			outputDir,
			input,
			output,
			input,
			output
		)
	end
	local batPath = path_for_bat .. "export_" .. name .. ".bat"
	local batFile = io.open(batPath, "w")
	batFile:write(shCommands)
	batFile:close()

	local command = string.format(
		"cmd /c \"%s\"",
		escape_path(batPath)
	)

	if executeCommand then
		os.execute(command)
	end
end

return module