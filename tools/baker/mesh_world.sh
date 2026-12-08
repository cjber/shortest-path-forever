#!/usr/bin/env bash
# Bake the complete maps under RAW. Set MAPS="0 1" to select maps, or LANES and COST_THREADS to cap parallelism.
# FULL (by default ~/.cache/agent-scratch/spf-terrain-full) holds RAW (rawtri), SURF (surf), OUT (out) and LOG (log).
# ROOT defaults to OUT/lua. LOG/bake.log collects both drivers' output; each stage also keeps its own job logs.
# Jobs run at nice 19 under the canonical drivers' memory limits (FLOOR_GB=6, CAP_MB=2930 by default).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
FULL=${FULL:-$HOME/.cache/agent-scratch/spf-terrain-full}
RAW=$(realpath -m "${RAW:-$FULL/rawtri}")
SURF=$(realpath -m "${SURF:-$FULL/surf}")
OUT=$(realpath -m "${OUT:-$FULL/out}")
LOG=$(realpath -m "${LOG:-$FULL/log}")
ROOT=$(realpath -m "${ROOT:-$OUT/lua}")

if [[ -n ${MAPS:-} ]]; then
	read -r -a maps <<<"${MAPS//$'\n'/ }"
else
	mapfile -t maps < <(find "$RAW" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -n)
fi
if ((${#maps[@]} == 0)); then
	echo "mesh_world.sh: no maps found under $RAW" >&2
	exit 1
fi

mkdir -p "$LOG"
exec 9>"$LOG/mesh_world.lock"
if ! flock -n 9; then
	echo "mesh_world.sh: another driver holds $LOG/mesh_world.lock" >&2
	exit 1
fi
renice -n 19 $$ >/dev/null

if [[ -n ${SHARD_ROWS:-} ]]; then
	echo "mesh_world.sh: SHARD_ROWS is no longer used because reach runs over whole maps" >&2
fi
limits=(--floor-gb "${FLOOR_GB:-6}" --cap-mb "${CAP_MB:-2930}")
if [[ -n ${LANES:-} ]]; then
	limits+=(--lanes "$LANES")
fi
encode=(--root "$ROOT")
if [[ -n ${COST_THREADS:-} ]]; then
	encode+=(--cost-threads "$COST_THREADS")
fi

{
	python3 "$HERE/surface_bake.py" "$RAW" "$SURF" --maps "${maps[@]}" "${limits[@]}" &&
		python3 "$HERE/mesh_bake.py" "$SURF" "$RAW" "$OUT" --maps "${maps[@]}" "${limits[@]}" "${encode[@]}"
} 2>&1 | tee -a "$LOG/bake.log"
