#!/bin/bash
# Cold-cache protocol for scripts/walkbench.swift (see DECISIONS.md 2026-08-18,
# "Concurrent subtree walking" open question).
#
# `sudo purge` needs a password, so cold cache comes from a freshly mounted
# volume instead: the tree lives on a sparse APFS disk image, and every
# benchmark arm runs on its own fresh attach — detaching drops the mounted
# filesystem's vnode/metadata caches, so neither arm can inherit warmth from
# the other. Arm order is randomized per repetition (rep 2 forced opposite to
# rep 1 so both orders always occur), 3 repetitions, then a warm bracket
# (back-to-back runs without remounting) to show what fully warm looks like
# and how cold "freshly mounted" actually is.
#
# Usage: walkbench.sh <workdir>            # full run: setup + benchmark
#        SKIP_SETUP=1 walkbench.sh <workdir>  # reuse existing image
#
# Results append to <workdir>/results.jsonl, one JSON object per run, tagged
# with rep/arm/cache-state context.

set -euo pipefail

WORKDIR="${1:?usage: walkbench.sh <workdir>}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
IMG="$WORKDIR/walkbench.sparseimage"
MNT="$WORKDIR/walkbench-mnt"
BIN="$WORKDIR/walkbench"
LOG="$WORKDIR/results.jsonl"
TREE="$MNT/tree"

mkdir -p "$WORKDIR"

note() { printf '%s %s\n' "$(date +%H:%M:%S)" "$*" >&2; }

record() { # record <context-json-fragment> <result-json-line>
    printf '{"ctx":%s,"result":%s}\n' "$1" "$2" >>"$LOG"
}

attach() {
    hdiutil attach -nobrowse -noverify -mountpoint "$MNT" "$IMG" >/dev/null
    sleep 1
}

detach() {
    local attempt
    for attempt in 1 2 3 4 5; do
        if hdiutil detach "$MNT" >/dev/null 2>&1; then return 0; fi
        sleep 2
    done
    hdiutil detach -force "$MNT" >/dev/null
}

note "building walkbench"
xcrun swiftc -O -o "$BIN" "$SCRIPT_DIR/walkbench.swift"

if [[ "${SKIP_SETUP:-0}" != "1" ]]; then
    note "creating 32g sparse APFS image"
    rm -f "$IMG"
    hdiutil create -quiet -type SPARSE -fs APFS -volname WalkBench -size 32g "$IMG"
    attach
    note "generating tree (deterministic, ~650k items)"
    GEN_RESULT="$("$BIN" gen "$TREE" 24 24 700)"
    record '{"phase":"gen"}' "$GEN_RESULT"
    note "gen: $GEN_RESULT"
    sync
    detach
fi

run_arm() { # run_arm <rep> <arm> <cache-state> <remount:0|1>
    local rep="$1" arm="$2" cache="$3" remount="$4" result
    if [[ "$remount" == "1" ]]; then attach; fi
    case "$arm" in
        seq) result="$("$BIN" walk-seq "$TREE")" ;;
        fan) result="$("$BIN" walk-fan "$TREE" 2)" ;;
    esac
    if [[ "$remount" == "1" ]]; then detach; fi
    record "{\"phase\":\"bench\",\"rep\":$rep,\"arm\":\"$arm\",\"cache\":\"$cache\"}" "$result"
    note "rep=$rep arm=$arm cache=$cache -> $result"
}

# Rep 1 order is a coin flip, rep 2 is forced opposite, rep 3 is a coin flip —
# randomized, with both orders guaranteed to occur.
FLIP1=$((RANDOM % 2))
FLIP3=$((RANDOM % 2))
declare -a ORDERS
ORDERS[1]=$([[ $FLIP1 == 1 ]] && echo "fan seq" || echo "seq fan")
ORDERS[2]=$([[ $FLIP1 == 1 ]] && echo "seq fan" || echo "fan seq")
ORDERS[3]=$([[ $FLIP3 == 1 ]] && echo "fan seq" || echo "seq fan")

for rep in 1 2 3; do
    note "rep $rep order: ${ORDERS[$rep]}"
    for arm in ${ORDERS[$rep]}; do
        run_arm "$rep" "$arm" "cold-mount" 1
    done
done

# Warm bracket: one mount, four runs back to back. The first seq is a fourth
# cold-mount datapoint; the rest measure the fully warm tree, which bounds how
# much residual warmth the cold-mount runs could have carried.
note "warm bracket"
attach
result="$("$BIN" walk-seq "$TREE")"; record '{"phase":"bench","rep":4,"arm":"seq","cache":"cold-mount"}' "$result"; note "warm-bracket seq(cold-mount) -> $result"
result="$("$BIN" walk-seq "$TREE")"; record '{"phase":"bench","rep":4,"arm":"seq","cache":"warm"}' "$result"; note "warm-bracket seq(warm) -> $result"
result="$("$BIN" walk-fan "$TREE" 2)"; record '{"phase":"bench","rep":4,"arm":"fan","cache":"warm"}' "$result"; note "warm-bracket fan(warm) -> $result"
result="$("$BIN" walk-fan "$TREE" 2)"; record '{"phase":"bench","rep":4,"arm":"fan","cache":"warm"}' "$result"; note "warm-bracket fan(warm2) -> $result"
detach

note "done; results in $LOG"
