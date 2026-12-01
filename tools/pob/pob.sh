#!/usr/bin/env bash
# Run a headless PoB agent script.
#
#   tools/pob/pob.sh fields.lua [build.xml] [--nested]
#   tools/pob/pob.sh probe.lua build.xml --item weapon.txt --indent
#
# The working directory must be src/ (Launch.lua and the data files are loaded
# by relative path), so this wrapper handles that.  Set POB_LUAJIT to point at a
# LuaJIT that understands PoB's dialect; see build-luajit.sh.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
invoked_from="$PWD"

luajit="${POB_LUAJIT:-}"
if [ -z "$luajit" ]; then
	for candidate in \
		"$here/.luajit/LuaJIT/src/luajit.exe" \
		"$here/.luajit/LuaJIT/src/luajit" \
		"$(command -v luajit 2>/dev/null || true)"; do
		if [ -n "$candidate" ] && [ -x "$candidate" ]; then
			luajit="$candidate"
			break
		fi
	done
fi

if [ -z "$luajit" ]; then
	cat >&2 <<'EOF'
pob.sh: no usable luajit found.

PoB uses `continue`, `?.` and compound assignment, so a stock LuaJIT will not
load the sources.  Build the pinned one:

    tools/pob/build-luajit.sh

or point POB_LUAJIT at an existing build.
EOF
	exit 2
fi

cd "$root/src"
export LUA_PATH="./?.lua;./?/init.lua;../runtime/lua/?.lua;../runtime/lua/?/init.lua"
export LUA_CPATH="../runtime/?.dll"

# The agent script path is resolved before the chdir, so relative paths keep
# pointing at the caller's directory.  Its arguments travel in POB_AGENT_ARGS
# because PoB's own startup consumes the command line.
script="${1:-}"
[ -n "$script" ] && shift
case "$script" in
	/*) ;;
	*) script="$invoked_from/$script" ;;
esac

if [ "$#" -gt 0 ]; then
	POB_AGENT_ARGS="$(printf '%s\t' "$@")"
	export POB_AGENT_ARGS
fi

exec "$luajit" "$here/boot.lua" "$script"