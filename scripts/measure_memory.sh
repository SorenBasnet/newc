#!/usr/bin/env bash
# Measure newc's memory: launch build/app/Release/newc.app on a local test page, let it settle,
# record the physical footprint of the main process and every "newc Helper*" process, quit
# cleanly, repeat, and report the median. See docs/performance.md.
#
# Usage: scripts/measure_memory.sh [--runs N] [--settle SECONDS] [--page blank|article|images|all]
#                                  [--chromium-args "--switch=value ..."]
#   --chromium-args: extra Chromium/CEF switches for an experiment (newc passes its argv to
#   CefInitialize), e.g. --chromium-args "--disable-features=SpareRendererForSitePerProcess".
#
# - Test pages live in tests/perf/pages/ and are served by a throwaway python http.server bound
#   to 127.0.0.1 (no third-party content). The server's access log proves the page was loaded.
# - The page is chosen with the NSUserDefaults argument domain (-newc.homepage <url>): it overrides
#   the saved homepage for this launch only and does not write the user's preferences.
# - The app uses the normal profile (~/Library/Application Support/newc): the test page ends up
#   in newc's history. newc must not be running (it holds the profile lock).
# - No keystrokes or mouse events. Quit is an Apple Event ("quit"); macOS may ask once to allow
#   the terminal to control newc (Automation). Only processes of this bundle that this script
#   started are ever killed, and only if a clean quit fails.
# - BEFORE MEASURING: every launch reads the "Chromium Safe Storage" Keychain item (cookie
#   encryption key). With an ad-hoc signed build, macOS asks for the login password on each
#   launch, and a run that sits on that dialog is not a valid measurement (main process ~60 MB
#   instead of ~105 MB, page may never load, quit may take ~30 s). First sign with the stable local
#   certificate (scripts/make_signing_cert.sh, then scripts/build_app.sh) so the Keychain grant
#   survives rebuilds, launch newc once by hand and answer the prompt with "Always Allow".
#   Do NOT use --use-mock-keychain: this runs on the real profile and a different key would make
#   the saved cookies unreadable.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/app/Release/newc.app"
BIN="$APP/Contents/MacOS/newc"
PAGES="$ROOT/tests/perf/pages"
RUNS=3
SETTLE=10
PAGE=article
EXTRA_ARGS=""

usage() { sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; }
while [[ $# -gt 0 ]]; do
  case "$1" in
    --runs)   RUNS="${2:?--runs needs a number}"; shift 2 ;;
    --settle) SETTLE="${2:?--settle needs seconds}"; shift 2 ;;
    --page)   PAGE="${2:?--page needs a name}"; shift 2 ;;
    --chromium-args) EXTRA_ARGS="${2:?--chromium-args needs a value}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done
[[ "$RUNS" =~ ^[1-9][0-9]*$ ]] || { echo "--runs must be a positive integer" >&2; exit 2; }
[[ "$SETTLE" =~ ^[0-9]+$ ]] || { echo "--settle must be whole seconds" >&2; exit 2; }
case "$PAGE" in
  blank|article|images) PAGE_LIST=("$PAGE") ;;
  all) PAGE_LIST=(blank article images) ;;
  *) echo "--page must be blank, article, images or all" >&2; exit 2 ;;
esac

[[ -x "$BIN" ]] || { echo "newc is not built ($APP missing); run scripts/build_app.sh" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 is required (Xcode provides it)" >&2; exit 1; }
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Contents/Info.plist")"

# Any newc (this build or another copy) shares the profile lock: refuse to run alongside it.
if pgrep -x newc >/dev/null || pgrep -f '/newc Helper' >/dev/null; then
  echo "newc is already running; quit it first (it shares the profile lock)." >&2
  exit 1
fi
if ioreg -n Root -d1 2>/dev/null | grep -q '"CGSSessionScreenIsLocked"=Yes'; then
  echo "warning: the screen is locked; macOS may throttle rendering and skew the numbers." >&2
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/newc-mem.XXXXXX")"
SERVER_PID=""
STARTED_PIDS=""   # every newc pid seen during a run of ours (safe to kill as a last resort)

# Prints "pid<TAB>args" for every process of THIS bundle (main + helpers).
our_procs() {
  ps -axo pid=,args= | awk -v p="$APP/Contents/" '{
    pid=$1; sub(/^ *[0-9]+ /, ""); if (index($0, p) == 1) print pid "\t" $0 }'
}
our_pids() { our_procs | cut -f1; }

stop_app() {
  local pids i
  pids="$(our_pids | tr '\n' ' ')"
  [[ -z "${pids// /}" ]] && return 0
  # 1. Clean quit through the app's own quit flow (BRApplication terminate: -> requestQuit).
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >"$TMP/osa.log" 2>&1 &
  local osa=$!
  for ((i = 0; i < 300; i++)); do   # up to 30 s
    [[ -z "$(our_pids)" ]] && break
    sleep 0.1
  done
  kill "$osa" 2>/dev/null || true; wait "$osa" 2>/dev/null || true
  [[ -z "$(our_pids)" ]] && return 0
  # 2. Last resort: signal only pids we started that are still alive.
  echo "warning: newc did not quit cleanly; terminating the processes this script started" >&2; cat "$TMP/osa.log" >&2; our_procs | cut -c1-150 >&2
  for p in $(our_pids); do [[ " $STARTED_PIDS " == *" $p "* ]] && kill -TERM "$p" 2>/dev/null || true; done
  for ((i = 0; i < 50; i++)); do [[ -z "$(our_pids)" ]] && return 0; sleep 0.1; done
  for p in $(our_pids); do [[ " $STARTED_PIDS " == *" $p "* ]] && kill -KILL "$p" 2>/dev/null || true; done
  sleep 1
}

cleanup() {
  stop_app || true
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# Local static server on a free loopback port.
python3 -I -u -m http.server 0 --bind 127.0.0.1 --directory "$PAGES" >"$TMP/server.log" 2>&1 &
SERVER_PID=$!
PORT=""
for ((i = 0; i < 50; i++)); do
  PORT="$(sed -n 's/.*port \([0-9][0-9]*\).*/\1/p' "$TMP/server.log" | head -1)"
  [[ -n "$PORT" ]] && break
  sleep 0.1
done
[[ -n "$PORT" ]] || { echo "could not start the local page server" >&2; cat "$TMP/server.log" >&2; exit 1; }

measure_once() {   # $1 = page name, $2 = run number; writes $TMP/<page>.<run>.tsv
  local page="$1" run="$2" main="" i
  # Unique query string: python http.server sends Last-Modified, so without it Chromium may serve
  # the page from its HTTP cache (heuristic freshness) and the access-log check would miss it.
  local url="http://127.0.0.1:$PORT/$1.html?run=$$-$2-$RANDOM"
  local out="$TMP/$page.$run.tsv"
  local before; before="$(grep -c "GET /$page.html" "$TMP/server.log" || true)"
  # Detached launch through LaunchServices (so Info.plist LSEnvironment applies, like a real
  # launch). -n: new instance of this exact bundle; -F: no window restoration.
  local extra=()
  [[ -n "$EXTRA_ARGS" ]] && read -r -a extra <<<"$EXTRA_ARGS"
  open -n -F "$APP" --args -newc.homepage "$url" ${extra[@]+"${extra[@]}"}
  for ((i = 0; i < 200; i++)); do   # up to 20 s for the main process
    main="$(our_procs | awk -F'\t' -v b="$BIN" 'index($2, b) == 1 && $2 !~ /--type=/ {print $1; exit}')"
    [[ -n "$main" ]] && break
    sleep 0.1
  done
  [[ -n "$main" ]] || { echo "newc did not start" >&2; return 1; }
  sleep "$SETTLE"
  STARTED_PIDS="$STARTED_PIDS $(our_pids | tr '\n' ' ')"
  local after; after="$(grep -c "GET /$page.html" "$TMP/server.log" || true)"
  local loaded=1; [[ "$after" -gt "$before" ]] || loaded=0

  our_procs >"$TMP/procs.tsv"
  local args=() p
  for p in $(cut -f1 "$TMP/procs.tsv"); do args+=(-p "$p"); done
  local method=footprint
  if ! /usr/bin/footprint -f bytes --noCategories -j "$TMP/fp.json" "${args[@]}" >/dev/null 2>&1; then
    method=rss; rm -f "$TMP/fp.json"
  fi
  # Columns: pid, type, bytes, method, loaded, main pid
  python3 -I - "$TMP/procs.tsv" "$TMP/fp.json" "$method" "$loaded" "$main" >"$out" <<'PY'
import json, re, subprocess, sys
procs_f, fp_f, method, loaded, main = sys.argv[1:]
fp = {}
if method == "footprint":
    d = json.load(open(fp_f))
    for p in d.get("processes", []):
        aux = p.get("auxiliary", {})
        fp[p["pid"]] = aux.get("phys_footprint", p.get("footprint", 0))
for line in open(procs_f):
    pid, args = line.rstrip("\n").split("\t", 1)
    pid = int(pid)
    t = re.search(r"--type=(\S+)", args)
    kind = t.group(1) if t else "main"
    if kind == "utility":
        s = re.search(r"--utility-sub-type=(\S+)", args)
        kind = "utility:" + (s.group(1).split(".")[0] if s else "?")
    if pid in fp:
        b, m = fp[pid], "footprint"
    else:
        r = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()
        if not r:
            continue  # exited meanwhile
        b, m = int(r) * 1024, "rss"
    print(f"{pid}\t{kind}\t{b}\t{m}\t{loaded}\t{main}")
PY
  stop_app
  [[ -z "$(our_pids)" ]] || { echo "newc processes still alive after quit" >&2; return 1; }
  [[ "$loaded" == 1 ]] || echo "warning: run $run: $page.html was never requested (homepage override not honored?)" >&2
  sleep 2   # let the OS release the profile lock
}

for page in "${PAGE_LIST[@]}"; do
  for ((r = 1; r <= RUNS; r++)); do
    echo "[$page] run $r/$RUNS: launch, settle ${SETTLE}s, measure, quit" >&2
    measure_once "$page" "$r"
  done
done

CEF_VERSION="$(basename "$(cd "$ROOT/third_party/cef/current" 2>/dev/null && pwd -P)" 2>/dev/null || echo unknown)"
python3 -I - "$TMP" "$RUNS" "$SETTLE" "$(sw_vers -productVersion)" "$CEF_VERSION" "$EXTRA_ARGS" "${PAGE_LIST[@]}" <<'PY'
import json, statistics, sys, time
tmp, runs, settle, macos, cef, extra, *pages = sys.argv[1:]
runs = int(runs)
MB = 1024 * 1024
summary = {"date": time.strftime("%Y-%m-%d"), "macos": macos, "cef": cef, "runs": runs,
           "settle_s": int(settle), "chromium_args": extra, "unit": "MB", "pages": {}}
if extra:
    print(f"\nextra Chromium switches: {extra}")
med = lambda xs: round(statistics.median(xs) / MB, 1)
for page in pages:
    per_run = []
    for r in range(1, runs + 1):
        rows = [l.rstrip("\n").split("\t") for l in open(f"{tmp}/{page}.{r}.tsv") if l.strip()]
        per_run.append(rows)
    print(f"\n== page: {page}.html  ({runs} runs, settle {settle}s, metric: phys_footprint) ==")
    kinds = sorted({row[1] for rows in per_run for row in rows}, key=lambda k: (k != "main", k))
    hdr = f"{'process type':<28}" + "".join(f"{'run'+str(i+1):>14}" for i in range(runs)) + f"{'median':>10}"
    print(hdr); print("-" * len(hdr))
    by_kind = {}
    for k in kinds:
        vals, cells = [], []
        for rows in per_run:
            sel = [int(x[2]) for x in rows if x[1] == k]
            vals.append(sum(sel))
            cells.append(f"{len(sel)}x {sum(sel)/MB:7.1f}")
        by_kind[k] = {"count_median": statistics.median([sum(1 for x in rows if x[1] == k) for rows in per_run]),
                      "mb_median": med(vals)}
        print(f"{k:<28}" + "".join(f"{c:>14}" for c in cells) + f"{statistics.median(vals)/MB:>10.1f}")
    totals = [sum(int(x[2]) for x in rows) for rows in per_run]
    counts = [len(rows) for rows in per_run]
    print("-" * len(hdr))
    print(f"{'TOTAL':<28}" + "".join(f"{str(c)+'x '+format(t/MB,'7.1f'):>14}" for c, t in zip(counts, totals))
          + f"{statistics.median(totals)/MB:>10.1f}")
    methods = sorted({x[3] for rows in per_run for x in rows})
    loaded = all(rows and rows[0][4] == "1" for rows in per_run)
    print(f"spread (min-max total): {min(totals)/MB:.1f}-{max(totals)/MB:.1f} MB; method: {','.join(methods)};"
          f" page loaded in every run: {'yes' if loaded else 'NO'}")
    # A main process far below ~100 MB means the run sat on a dialog (usually the Keychain
    # "Chromium Safe Storage" prompt) and is not a valid measurement.
    suspect = [i + 1 for i, rows in enumerate(per_run)
               if sum(int(x[2]) for x in rows if x[1] == "main") < 80 * MB]
    if suspect:
        print(f"WARNING: runs {suspect} have a main process under 80 MB: probably blocked on a"
              " Keychain/permission dialog; re-measure after answering it with 'Always Allow'.")
    summary["pages"][page] = {"suspect_runs": suspect,
        "processes_median": statistics.median(counts),
        "total_median": med(totals), "total_min": med([min(totals)]), "total_max": med([max(totals)]),
        "by_type": by_kind, "method": ",".join(methods), "page_loaded": loaded}
print()
print(json.dumps(summary, separators=(",", ":")))
PY
