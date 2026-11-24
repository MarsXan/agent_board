#!/bin/zsh
# usage: scripts/dev/run-status.sh <project-folder> [--wait [minutes]]
# Prints the project's newest run from .agentboard/runs/<run>/state.json: its item and the size it got, its
# status and spend, each step's status, and its log. With --wait it first waits (up to 15 minutes, or the
# minutes given) while the run is still running, so it returns once the run finishes or waits for you.
set -euo pipefail
[[ -n ${1:-} ]] || { echo "usage: scripts/dev/run-status.sh <project-folder> [--wait [minutes]]" >&2; exit 2; }
states=(${1:A}/.agentboard/runs/*/state.json(NOn))
(( $#states )) || { echo "No runs in $1 yet" >&2; exit 1; }
state=$states[1]
if [[ ${2:-} == --wait ]]; then
  deadline=$(( SECONDS + ${3:-15} * 60 ))
  while [[ $(jq -r .status $state) == running ]] && (( SECONDS < deadline )); do sleep 5; done
fi
item=${1:A}/.agentboard/items/$(jq -r .itemID $state).md
if [[ -f $item ]]; then
  size=$(sed -n 's/^size: //p' $item | head -1)
  echo "item $(sed -n 's/^title: //p' $item | head -1): size ${size:-not set yet}"
fi
jq -r '
  "run \(.id): \(.status), spent $\((.spent // 0) * 100 | round / 100)",
  (.waiting // empty | "waiting at \(.node): \(.message)"),
  "steps: \([.nodes | to_entries[] | "\(.key) \(.value.status)"] | join(", "))",
  (.ledger[] | "  \(.at[11:19])  \(.node // "-")  \(.text)")' $state
