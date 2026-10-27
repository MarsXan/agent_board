#!/bin/zsh
# usage: scripts/dev/shot.sh <pid> <name>
# Screenshots that process's largest window into build/dev/shots/<name>.png, plus a 1600 px copy whose path it prints.
# The window can be in the background, but SwiftTerm only draws terminals while they are on screen.
set -euo pipefail
cd "${0:A:h}/../.."
[[ -x build/dev/winid ]] || scripts/dev/build.sh >/dev/null
mkdir -p build/dev/shots
id=$(build/dev/winid $1)
[[ -n $id ]] || { echo "No window for PID $1" >&2; exit 1; }
screencapture -x -o -l $id build/dev/shots/$2.png
sips -Z 1600 build/dev/shots/$2.png --out build/dev/shots/$2_small.png >/dev/null
echo $PWD/build/dev/shots/$2_small.png
