#!/bin/sh
# Usage: run.sh <model.pv> <library>...
# Runs ProVerif (PROVERIF, or proverif in PATH) on the model with the libraries,
# writes out/<model>.log, prints the results and the time.
set -e
d=$(dirname "$(readlink -f "$0")")
proverif=${PROVERIF:-proverif}
model=$1
shift
libs=""
for l in "$@"; do libs="$libs -lib $d/$l"; done
mkdir -p "$d/out"
log="$d/out/$(basename "$model" .pv).log"
start=$(date +%s)
"$proverif" $libs "$d/$model" > "$log" 2>&1 || true
end=$(date +%s)
grep -E '^(RESULT|Error)|rror:' "$log" || true
echo "time: $((end - start)) s"
