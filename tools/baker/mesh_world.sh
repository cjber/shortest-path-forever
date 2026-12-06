#!/usr/bin/env bash
# The walking mesh of whole maps, from raw triangles to the packed blocks, a few rows of tiles at a time:
#     tools/baker/mesh_world.sh                  # every map under RAW
#     MAPS="0 1" SHARD_ROWS=4 tools/baker/mesh_world.sh
# Per map, each shard of SHARD_ROWS tile rows runs, in order, the surface build, falls, portals, prune and encode
# passes of tools/baker/mesh_bake.py over the rows each pass needs: a tile's falls read its neighbours' surfaces, its
# prune its neighbours' falls, its encode its neighbours' prune, so a shard's passes widen by a row each step back. A
# tile whose output exists is skipped, so a stopped driver resumes where it was; a failed tile stops the driver at the
# end of its pass, and a run once the failure is fixed retries it. Once every map is encoded, the blocks are packed
# under ROOT.
#
# Every job runs at nice 19 and starts only while MemAvailable stays FLOOR_GB above what a job of its pass can hold;
# each pass runs as many jobs at once as MemAvailable allows when it starts, at most one per CPU, and an encode's cost
# search shares the CPUs among the encodes running at once. One line per tile and pass, with its seconds and peak
# resident memory, goes to LOG/bake.log, each job's own output to LOG/PASS/MAP/RR_CC.log. Only one driver runs at a
# time (LOG/mesh_world.lock).
#
# FULL (~/.cache/agent-scratch/spf-terrain-full) holds RAW (FULL/rawtri, MAP/RR_CC.rawtri as tools/baker/raw_extract.py
# writes them), SURF, OUT (tools/baker/mesh_bake.py's OUTDIR), LOG and ROOT (OUT/lua) unless they are given.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
FULL=${FULL:-$HOME/.cache/agent-scratch/spf-terrain-full}
RAW=$(realpath -m "${RAW:-$FULL/rawtri}")
SURF=$(realpath -m "${SURF:-$FULL/surf}")
OUT=$(realpath -m "${OUT:-$FULL/out}")
LOG=$(realpath -m "${LOG:-$FULL/log}")
ROOT=$(realpath -m "${ROOT:-$OUT/lua}")
SHARD_ROWS=${SHARD_ROWS:-4}
FLOOR_GB=${FLOOR_GB:-6}
MAPS=${MAPS:-$(find "$RAW" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -n | tr '\n' ' ')}

mkdir -p "$LOG"
exec 9>"$LOG/mesh_world.lock"
if ! flock -n 9; then
	echo "mesh_world.sh: another driver holds $LOG/mesh_world.lock" >&2
	exit 1
fi
renice -n 19 $$ >/dev/null
cd "$REPO"

# The compiled stages, built once before any job starts.
read -r SURFACE FALLS PORTALS < <(python3 -c "
import sys
sys.path[:0] = ['tools/baker', 'tools']
import mesh_gen, mesh_portals, surface_build, surface_falls
surface_build.binary(mesh_gen.FLOOD)
print(surface_build.binary(), surface_build.binary(surface_falls.SOURCE), surface_build.binary(mesh_portals.SOURCE))")
mkdir -p "$OUT"
if [ ! -s "$OUT/seeds.txt" ]; then
	luajit tools/baker/mesh_seeds.lua >"$OUT/seeds.txt.tmp"
	mv "$OUT/seeds.txt.tmp" "$OUT/seeds.txt"
fi

# MB a job of each pass may hold: the peak resident memory measured on a large tile (52_35), with a margin; an
# encode's is its own and its cost search's
need() {
	case $1 in
	surface) echo 1000 ;;
	falls) echo 300 ;;
	portals) echo 200 ;;
	prune) echo 1000 ;;
	encode) echo 2000 ;;
	esac
}
CAP_MB=2930 # address space each job may take (ulimit -v), as tools/baker/mesh_bake.py's lanes

available_mb() { awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo; }

# jobs of a pass to start at once: what MemAvailable holds above the floor, at least one, at most the CPUs
lanes() {
	local n=$((($(available_mb) - FLOOR_GB * 1024) / $(need "$1")))
	local cpus
	cpus=$(nproc)
	((n > cpus)) && n=$cpus
	((n < 1)) && n=1
	echo "$n"
}

output() { # PASS MAP TILE
	case $1 in
	surface) echo "$SURF/$2/$3.surf" ;;
	falls) echo "$OUT/falls/$2/$3.falls" ;;
	portals) echo "$OUT/portals/$2/$3.portals" ;;
	prune) echo "$OUT/$2/$3.pruned" ;;
	encode) printf '%s/spm/%04d_%s.far\n' "$OUT" "$2" "$3" ;;
	esac
}

job() { # PASS MAP TILE: one tile's pass, unless its output exists
	local pass=$1 map=$2 tile=$3 out
	out=$(output "$pass" "$map" "$tile")
	[ -e "$out" ] && return 0
	local r=$((10#${tile%_*})) c=$((10#${tile#*_}))
	local argv
	case $pass in
	surface) argv=("$SURFACE" "$RAW" "$map" "$r" "$c" "$out") ;;
	falls) argv=("$FALLS" "$SURF" "$RAW" "$map" "$r" "$c" "$out") ;;
	portals) argv=("$PORTALS" "$SURF" "$RAW" "$(output falls "$map" "$tile")" "$map" "$r" "$c" "$out") ;;
	prune) argv=(python3 tools/baker/mesh_bake.py prune "$SURF" "$OUT" "$map" "$r" "$c") ;;
	encode) argv=(python3 tools/baker/mesh_bake.py encode "$OUT" "$map" "$r" "$c" "$COST_THREADS") ;;
	esac
	while (($(available_mb) < FLOOR_GB * 1024 + $(need "$pass"))); do
		sleep 20
	done
	mkdir -p "$(dirname "$out")" "$LOG/$pass/$map"
	python3 - "$pass" "$map" "$tile" "$LOG" "$CAP_MB" "${argv[@]}" <<'EOF'
import resource, subprocess, sys, time
pass_, map_, tile, log, cap, *argv = sys.argv[1:]
limit = int(cap) << 20
start = time.monotonic()
with open(f"{log}/{pass_}/{map_}/{tile}.log", "w") as out:
    code = subprocess.run(argv, stdout=out, stderr=subprocess.STDOUT,
                          preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_AS, (limit, limit))).returncode
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss / 1024
line = f"{pass_}\t{map_}\t{tile}\texit {code}\t{time.monotonic() - start:.1f} s\tpeak {peak:.0f} MB"
with open(f"{log}/bake.log", "a") as f:
    f.write(line + "\n")
print(line, flush=True)
sys.exit(code)
EOF
}
export -f job output available_mb need
export SURFACE FALLS PORTALS RAW SURF OUT LOG CAP_MB FLOOR_GB

# PASS MAP LO HI: the pass over the map's tiles (TILES) in rows LO to HI
run_pass() {
	local pass=$1 map=$2 lo=$3 hi=$4 t
	local todo=()
	for t in $TILES; do
		local r=$((10#${t%_*}))
		((r >= lo && r <= hi)) || continue
		[ "$pass" = surface ] || [ -e "$SURF/$map/$t.surf" ] || continue
		[ -e "$(output "$pass" "$map" "$t")" ] || todo+=("$t")
	done
	((${#todo[@]})) || return 0
	local n
	n=$(lanes "$pass")
	echo "$(date +%T) map $map rows $lo-$hi: $pass ${#todo[@]} tiles, $n at once"
	COST_THREADS=$(($(nproc) / n > 0 ? $(nproc) / n : 1))
	export COST_THREADS
	printf '%s\n' "${todo[@]}" | xargs -P "$n" -I{} bash -c 'job "$@"' _ "$pass" "$map" {}
}

for map in $MAPS; do
	TILES=$(find "$RAW/$map" -name '*.rawtri' -printf '%f\n' | sed 's/\.rawtri$//' | sort)
	[ -n "$TILES" ] || continue
	rows=$(echo "$TILES" | sed 's/_.*//' | sort -un | sed 's/^0*\([0-9]\)/\1/')
	first=$(echo "$rows" | head -1)
	last=$(echo "$rows" | tail -1)
	for ((a = first; a <= last; a += SHARD_ROWS)); do
		b=$((a + SHARD_ROWS - 1))
		[ -e "$LOG/done/$map.$a-$b" ] && continue
		run_pass surface "$map" $((a - 3)) $((b + 3))
		run_pass falls "$map" $((a - 2)) $((b + 2))
		run_pass portals "$map" $((a - 2)) $((b + 2))
		run_pass prune "$map" $((a - 1)) $((b + 1))
		run_pass encode "$map" "$a" "$b"
		mkdir -p "$LOG/done"
		touch "$LOG/done/$map.$a-$b"
	done
done

python3 - "$OUT/spm" "$ROOT" <<'EOF'
import sys
sys.path[:0] = ["tools/baker", "tools"]
from pathlib import Path
import mesh_blocks
blobs, fars = mesh_blocks.read_blobs(Path(sys.argv[1]))
names = mesh_blocks.write(Path(sys.argv[2]), blobs, fars)
print(f"{sys.argv[2]}/Mesh: {len(blobs)} tiles in {len(names)} blocks")
EOF
