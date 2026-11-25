#!/usr/bin/env bash
# Builds the Odin compiler odgx needs, and the vendor libraries the Odin release
# ships no Linux build of. Run inside the shell of shell.nix:
#
#   nix-shell odgx/tools/linux/shell.nix --run 'bash odgx/tools/linux/build-odin.sh <dir>'
#
# <dir> is where Odin is cloned, ~/odin by default. Put the printed folder on PATH.
# Running it again checks out the same commit and rebuilds only what is missing.
set -euo pipefail

ODIN_COMMIT=9a6991685ddf663956d9836602eb421e141fc443
dir="${1:-$HOME/odin}"

if [ ! -d "$dir/.git" ]; then
	git clone -q https://github.com/odin-lang/Odin "$dir"
fi
cd "$dir"
if [ "$(git rev-parse HEAD)" != "$ODIN_COMMIT" ]; then
	git fetch -q origin
	git checkout -q "$ODIN_COMMIT"
	rm -f odin
fi
if [ ! -x odin ]; then
	./build_odin.sh release
fi
if [ ! -f vendor/stb/lib/stb_truetype.a ]; then
	sh vendor/stb/src/build_stb.sh unix
fi
if [ ! -f vendor/kb_text_shape/lib/kb_text_shape.a ]; then
	sh vendor/kb_text_shape/src/build_unix.sh
fi
./odin version
echo "$dir"
