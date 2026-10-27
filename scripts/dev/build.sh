#!/bin/zsh
# Compiles the test helpers into build/dev: axtool (drives a window by PID) and winid (finds its window).
set -euo pipefail
cd "${0:A:h}/../.."
mkdir -p build/dev
for tool in axtool winid; do swiftc -O scripts/dev/$tool.swift -o build/dev/$tool; done
echo "Built build/dev/axtool and build/dev/winid"
