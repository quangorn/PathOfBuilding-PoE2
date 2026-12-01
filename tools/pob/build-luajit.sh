#!/usr/bin/env bash
# Build the LuaJIT dialect PoB needs into tools/pob/.luajit/ (gitignored).
#
# PoB's sources use `continue`, `?.`, `??` and compound assignment, which stock
# LuaJIT 2.1 (winget, luarocks, most CI images) rejects.  The pinned commit is
# the one from the repository's Dockerfile, so this reproduces the runtime the
# project itself builds.
#
# Requires a POSIX toolchain (gcc, make, git) - on Windows that means Cygwin.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dest="$here/.luajit"
pin="${POB_LUAJIT_COMMIT:-2460b3ff93a1c955de3d62cfc825de7d68dc272e}"

mkdir -p "$dest"
if [ ! -d "$dest/LuaJIT/.git" ]; then
	rm -rf "$dest/LuaJIT"
	git clone https://github.com/LuaJIT/LuaJIT "$dest/LuaJIT"
fi

cd "$dest/LuaJIT"
git fetch --quiet origin
git checkout --quiet "$pin"
make -j"$(nproc 2>/dev/null || echo 4)" >/dev/null

echo "built: $dest/LuaJIT/src/luajit.exe"
"$dest/LuaJIT/src/luajit.exe" -v