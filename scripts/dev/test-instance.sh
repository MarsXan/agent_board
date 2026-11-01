#!/bin/zsh
# usage: scripts/dev/test-instance.sh [project-folder] [board-file]
# Opens a second AgentBoard that reads and writes only the given board file (default build/dev/board.json),
# so your own board and its consoles are untouched. Given a project folder, the board file is reset to an
# empty board on that folder. Its worktrees, spending and log sit beside the board file too, so cleaning up
# worktrees there can't touch yours. Prints the new instance's PID.
set -euo pipefail
project=${1:+${1:A}}
cd "${0:A:h}/../.."
# AGENTBOARD_APP picks another build, like build/isolated/Build/Products/Debug/AgentBoard.app.
app=${AGENTBOARD_APP:-build/Build/Products/Debug/AgentBoard.app}
[[ -d $app ]] || { echo "Build the app first (scripts/run.sh)" >&2; exit 1; }
board=${2:-build/dev/board.json}
board=${board:A}
mkdir -p "${board:h}"
if [[ -n $project ]]; then
  printf '{"version":1,"projectPath":"%s","tiles":[],"teams":[],"defaultKind":"claude","useWorktrees":false,"magnification":1,"visibleCenterX":20000,"visibleCenterY":20000}\n' "$project" > "$board"
fi
before=" $( (pgrep -x AgentBoard || true) | tr '\n' ' ') "
open -g -n --env AGENTBOARD_BOARD_FILE="$board" --env AGENTBOARD_WORKTREES="${board:h}/worktrees" \
  --env AGENTBOARD_LOG_FILE="${board:h}/agentboard.log" "$app" --args -ApplePersistenceIgnoreState YES
for _ in {1..50}; do
  for pid in $(pgrep -x AgentBoard || true); do
    [[ $before == *" $pid "* ]] || { echo $pid; exit 0; }
  done
  sleep 0.2
done
echo "The test instance didn't start" >&2
exit 1
