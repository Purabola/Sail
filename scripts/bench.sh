#!/bin/bash
# Memory benchmark. Opens the same 10 sites in the release app, twice:
#   awake:  all 10 tabs loaded (what you'd pay with no sleep system)
#   asleep: same, then every background tab put to sleep (what Sail actually costs)
# and measures real memory (phys_footprint, the "Memory" column in Activity Monitor)
# of Sail and every WebKit process it started. Fails if a total exceeds the budget.
#
#   scripts/bench.sh            build the app first, then run
#   scripts/bench.sh --no-build use the existing build/Sail.app
#
# Uses a throwaway save folder, so your real tabs are never touched.
set -euo pipefail
cd "$(dirname "$0")/.."

# Budgets in MB. Raise them only on purpose, with a reason in the commit message.
# 2026-10-18: app budget raised 60 → 100 MB (Arc's main process alone measured ~1 GB).
# UI shakedown baseline (launched with a real window, measured after slept tabs' processes wind
# down): app 49 MB, asleep total 122 MB (visible tab: Hacker News), all awake 2.1 GB.
BUDGET_APP_MB=100       # Sail's own process, "asleep" run
BUDGET_ASLEEP_MB=200    # everything, "asleep" run
SITES="https://en.wikipedia.org/wiki/Sailing,https://github.com/apple/swift,https://www.theverge.com,https://www.reddit.com/r/macapps/,https://www.youtube.com,https://www.apple.com,https://www.amazon.com,https://www.cnn.com,https://stackoverflow.com/questions,https://news.ycombinator.com"

[[ "${1:-}" == "--no-build" ]] || scripts/bundle.sh >/dev/null
APP="$PWD/build/Sail.app"

# Launch through LaunchServices, like opening it from the Dock, so it gets a real window
# (starting the binary directly from a shell can leave it windowless). Prints the new pid.
launch() {  # $1 = log file, then KEY=VALUE environment settings
    local log=$1; shift
    local before; before=$(pgrep -f "$APP/Contents/MacOS/Sail" | sort)
    local args=(); for kv in "$@"; do args+=(--env "$kv"); done
    open -g -n -a "$APP" --stdout "$log" --stderr "$log" "${args[@]}"  # -g: don't take focus
    for _ in $(seq 1 40); do
        local pid; pid=$(comm -13 <(echo "$before") <(pgrep -f "$APP/Contents/MacOS/Sail" | sort) | head -1)
        [[ -n "$pid" ]] && { echo "$pid"; return; }
        sleep 0.25
    done
}

# phys_footprint of one pid, in MB.
footprint_mb() {
    footprint "$1" 2>/dev/null | awk '/phys_footprint:/ {
        v = $2; u = $3
        if (u == "KB") v /= 1024; else if (u == "GB") v *= 1024; else if (u == "B") v /= 1048576
        printf "%.0f", v; exit }'
}

webkit_pids() { pgrep -f 'com\.apple\.WebKit\.(WebContent|GPU|Networking)' | sort; }

# The ad blocker downloads and compiles its lists once, then reuses them. Every run shares one
# warmed-up copy so we measure normal use, not the one-time compile.
BLOCKER_CACHE="build/bench-blocker"
if [[ ! -d "$BLOCKER_CACHE/Compiled" ]] || [[ -z "$(ls "$BLOCKER_CACHE/Compiled" 2>/dev/null)" ]]; then
    echo "Warming up the ad blocker cache (one time)..."
    warm=$(mktemp -d "${TMPDIR:-/tmp}/sail-bench.XXXX")
    mkdir -p "$BLOCKER_CACHE"
    ln -s "$PWD/$BLOCKER_CACHE" "$warm/Blocker"
    warm_pid=$(launch /dev/null "SAIL_STATE_DIR=$warm")
    for _ in $(seq 1 60); do
        [[ -n "$(ls "$BLOCKER_CACHE/Compiled" 2>/dev/null)" ]] && [[ -f "$BLOCKER_CACHE/manifest.json" ]] && break
        sleep 1
    done
    sleep 5
    kill "$warm_pid" 2>/dev/null
    rm -rf "$warm"
fi

run() {  # $1 = label, $2 = "1" to sleep background tabs
    local label=$1 sleep_flag=$2 state log before pid
    state=$(mktemp -d "${TMPDIR:-/tmp}/sail-bench.XXXX")
    ln -s "$PWD/$BLOCKER_CACHE" "$state/Blocker"
    log="$state/log.txt"
    before=$(webkit_pids)

    if [[ "$sleep_flag" == 1 ]]; then
        pid=$(launch "$log" "SAIL_STATE_DIR=$state" "SAIL_BENCH_URLS=$SITES" "SAIL_BENCH_SLEEP=1")
    else
        pid=$(launch "$log" "SAIL_STATE_DIR=$state" "SAIL_BENCH_URLS=$SITES")
    fi

    # Opening 10 sites takes ~50 s, plus settling time.
    for _ in $(seq 1 180); do
        grep -q '^\[bench\] ready' "$log" && break
        sleep 1
    done
    if ! grep -q '^\[bench\] ready' "$log"; then
        echo "Benchmark run '$label' never reported ready"; kill "$pid" 2>/dev/null; exit 1
    fi

    local app_mb total_mb=0 content_mb=0 content_n=0 other_mb=0 p mb sizes=
    app_mb=$(footprint_mb "$pid")
    total_mb=$app_mb
    for p in $(comm -13 <(echo "$before") <(webkit_pids)); do
        mb=$(footprint_mb "$p"); [[ -z "$mb" ]] && continue
        total_mb=$((total_mb + mb))
        if ps -o command= -p "$p" | grep -q WebContent; then
            content_mb=$((content_mb + mb)); content_n=$((content_n + 1)); sizes="$sizes $mb"
        else
            other_mb=$((other_mb + mb))
        fi
    done

    printf "%-7s %s\n" "$label" "$(grep '^\[bench\] ready' "$log" | sed 's/\[bench\] ready //')"
    printf "        Sail app:          %5s MB\n" "$app_mb"
    printf "        Page processes:    %5s MB  (%s processes:%s MB)\n" "$content_mb" "$content_n" "$(echo $sizes | tr ' ' '\n' | sort -rn | tr '\n' ' ' | sed 's/ $//; s/ /, /g; s/^/ /')"
    printf "        GPU + networking:  %5s MB\n" "$other_mb"
    printf "        TOTAL:             %5s MB\n" "$total_mb"

    kill "$pid" 2>/dev/null
    while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done
    rm -rf "$state"
    sleep 3  # let WebKit processes exit before the next run
    LAST_APP_MB=$app_mb
    LAST_TOTAL_MB=$total_mb
}

echo "Sail memory benchmark: 10 sites ($(date '+%Y-%m-%d %H:%M'))"
run awake 0
AWAKE_TOTAL=$LAST_TOTAL_MB
run asleep 1
echo
echo "Sleep saves $((AWAKE_TOTAL - LAST_TOTAL_MB)) MB with 10 tabs open."

status=0
if (( LAST_APP_MB > BUDGET_APP_MB )); then
    echo "OVER BUDGET: Sail app ${LAST_APP_MB} MB > ${BUDGET_APP_MB} MB"; status=1
fi
if (( LAST_TOTAL_MB > BUDGET_ASLEEP_MB )); then
    echo "OVER BUDGET: total ${LAST_TOTAL_MB} MB > ${BUDGET_ASLEEP_MB} MB"; status=1
fi
(( status == 0 )) && echo "Within budget (app ≤ ${BUDGET_APP_MB} MB, total ≤ ${BUDGET_ASLEEP_MB} MB)."
exit $status
