# Using `bun_extract_file.exe`

GGPK_OR_STEAM_DIR is the fully qualified path of where your Content.ggpk is located
Example: "C:\Program Files (x86)\Grinding Gear Games\Path of Exile\Content.ggpk"

## Options
Extract a file list of all files in the GGPK
`bun_extract_file list-files GGPK_OR_STEAM_DIR`
**EXAMPLE**: `.\bun_extract_file.exe list-files "C:\Program Files (x86)\Grinding Gear Games\Path of Exile 2\Content.ggpk" > file_list.log`

Extract a list of specific files from the GGPK
`bun_extract_file extract-files GGPK_OR_STEAM_DIR OUTPUT_DIR [FILE_PATHS...]`

Extract a regex-based list of files from the GGPK
`bun_extract_file extract-files [--regex] GGPK_OR_STEAM_DIR OUTPUT_DIR [FILE_PATHS...]`
If `--regex` is given, all input lines or command line list are treated as C++ <regex> regexes which are roughly ECMAScript.
**EXAMPLE**: `.\bun_extract_file.exe extract-files --regex "C:\Program Files (x86)\Grinding Gear Games\Path of Exile 2\Content.ggpk" . "^Data/\w+\.datc64$"`
This should dump all the English .dat files

Prebuilt `bun_extract_file.exe` + `libbun.dll` + `libooz.dll` are available in the
[zao/ooz releases](https://github.com/zao/ooz/releases) (`bun-<ver>-x64-Release.zip`);
otherwise build from source with CMake + Visual Studio (see CONTRIBUTING.md).

## texconv.exe (DDS -> PNG)

`../Tree/nvtt.lua` converts extracted DDS textures to PNG for the passive-tree
line-slicing step. It first tries a standalone `texconv.exe` placed in this
directory (from the [microsoft/DirectXTex releases](https://github.com/microsoft/DirectXTex/releases),
which handles BC7), and only falls back to NVIDIA Texture Tools Exporter's
`nvtt_export.exe` on PATH if texconv fails.