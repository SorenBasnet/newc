# Performance: memory

Goal: keep newc as light on RAM as possible without losing capability or security.
This file holds how we measure, the current baseline, and the ranked list of proposals.

## How to measure

```
scripts/measure_memory.sh [--runs N] [--settle S] [--page blank|article|images|all] \
                          [--chromium-args "--switch ..."]
```

- Uses `build/app/Release/newc.app` (run `scripts/build_app.sh` first). Refuses to run while any
  newc is running (profile lock).
- Serves `tests/perf/pages/` from a throwaway `python3 -m http.server` on 127.0.0.1 and launches
  newc with `open -n -F newc.app --args -newc.homepage <url>`. `-newc.homepage` uses the
  NSUserDefaults argument domain: it overrides the saved homepage for that launch only and does
  not write the preferences (checked with `defaults read com.sorenbasnet.newc`: no key written).
  A unique query string defeats Chromium's HTTP cache, so the server's access log proves the
  page was really requested.
- Waits `--settle` seconds (default 10), then records each process of the bundle (main plus every
  `newc Helper*`), classified by `--type=` (`renderer`, `gpu-process`, `utility:network`,
  `utility:storage`, ...). Metric: **phys_footprint** from `/usr/bin/footprint` (what Activity
  Monitor shows as "Memory"; includes compressed memory, so it is stable under system memory
  pressure). Falls back to `ps` RSS if `footprint` fails.
- Quits with the Apple Event `tell application id "com.sorenbasnet.newc" to quit` (the app's
  normal quit flow), waits for every process to exit, and only as a last resort signals the
  processes it started. No keystrokes or mouse events.
- Prints a per-run table, the median, the min-max spread of the total, flags suspect runs (main
  process under 80 MB) and ends with a one-line JSON summary.
- `--chromium-args` passes extra Chromium switches for experiments without touching product code:
  newc hands its argv to `CefInitialize`, and `CefSettings.command_line_args_disabled` is 0.
- Side effect: the test page is recorded in newc's history (the real profile is used; Foundation
  ignores `$HOME`, so the profile cannot be redirected from the outside).

### Before measuring: the Keychain prompt

Every launch reads the "Chromium Safe Storage" Keychain item (the cookie encryption key). The
build is signed ad hoc (`scripts/build_app.sh` falls back to ad hoc when no local certificate
exists), so the Keychain grant does not stick and macOS asks for the login password on each launch.
A run that waits on that dialog is not a valid measurement. Do this once first:

1. `scripts/make_signing_cert.sh`, then `scripts/build_app.sh`. A stable signing identity lets
   the Keychain grant survive rebuilds.
2. Launch newc by hand once and answer the Keychain prompt with **Always Allow**.
3. Then run the script.

**Never** use `--use-mock-keychain` for measurements: the script runs on the real profile, and a
different key would make the saved cookies unreadable.

## Baseline (PRELIMINARY)

2026-12-14, macOS 15.6.1 (Apple Silicon, 16 GB), CEF 150.0.21+ga61e9a5+chromium-150.0.7871.255,
Release build of the working tree on `feature/ai-meaning`, ad-hoc signed, sandbox ON, one window,
one tab, settle 10 s.

**Why preliminary:** the Keychain prompt above was showing during these runs, and the user was
using the machine (other apps were frontmost). Runs with a main process of about 58-61 MB
(instead of ~105-110 MB) are taken to be runs that sat on that dialog and are **excluded** below.
Those were: blank, 2 of 9 runs (plus one more where the page was never requested); article, 1 of
6. Several runs also needed ~30 s or a signal to quit, which is consistent with a dialog still
being open. The included runs are consistent with each other (article: 267-271 MB), but they should
be re-measured once the Keychain grant is in place.

Total = sum of per-process phys_footprint (MB). Median of the valid runs, spread = min-max.

| Page | Valid runs | Processes | main | GPU | renderers (2) | network | storage | **Total** | Spread |
|---|---|---|---|---|---|---|---|---|---|
| `blank.html` | 5 | 6 | 107 | 43 | 54.5 | 24 | 19.5 | **249** | 247-250 (one outlier at 355: GPU 146 MB) |
| `article.html` (72 KB of text) | 5 | 6 | 109 | 56 | 59.7 | 22-24 | 19.5 | **268** | 267-271 |
| `images.html` (24 x 1600x1000 canvas PNGs) | 6 | 6 | 143 | 91-242 | 82-139 | 24 | 19.5 | **~411** | 383-544 |

Process set (6, same for every page): main, GPU, network service, storage service and **two**
renderers. In a single-tab session on the article page, one renderer was ~36 MB (the page) and
the other ~24 MB, with no page in it, and it was started after the page's renderer
(`--renderer-client-id=7` vs 6). That is the signature of Chromium's **spare renderer**, a
process kept warm for the next navigation. (Inferred, not yet confirmed by switching it off.)

The images page is noisy: GPU and renderer memory depend on how far rasterisation and image decode
have got when the sample is taken. Use a longer `--settle` (20-30 s) and more runs for that page.

### Where the main process's memory goes

`vmmap --summary` of the main process (article page, ~107 MB footprint):

- ~79 MB **PartitionAlloc** ("Memory Tag 253", dirty + compressed): Chromium's browser-side heap.
  Chromium on macOS routes `malloc` through PartitionAlloc as well, so **our Swift/ObjC objects
  live in the same heap**. The default malloc zones hold only ~1.5 MB. `heap` cannot inspect the
  PartitionAlloc zone ("Can't examine target process's malloc zone PartitionAlloc_..."), so
  the Swift UI's share cannot be split out with `heap`. Use Instruments (Allocations) for that.
- ~15 MB dirty/compressed `__DATA*` of the loaded frameworks, a few MB of CoreAnimation/AppKit.
- `__TEXT` and mapped files are clean, shared and not counted in the footprint.

During the runs a large part of the main heap was compressed (about 57 of 79 MB), because the
machine was under memory pressure: ~6.5 GB wired, millions of pageouts. Footprint counts
compressed memory, so totals are comparable across runs. Resident size (RSS) is not, so do not
compare RSS numbers.

## Proposals (ranked by saving / risk)

Nothing below has been applied. None of the switch experiments could be run yet (launches were
paused because of the Keychain prompt). Every estimate is from the baseline breakdown, not from an
A/B test, and must be confirmed with `--chromium-args` before any code change.

How a switch would ship: the bridge passes no `CefApp` to `CefInitialize` today
(`bridge/BREngine.mm`). Shipping a switch means adding a bridge-internal `CefApp` whose
`OnBeforeCommandLineProcessing` (`include/cef_app.h`) appends it for the browser process. That
belongs in `docs/architecture.md` first, as an internal engine setting with no Swift API.

### Safe to try first

**1. Turn off the spare renderer.** Switch: `--disable-features=SpareRendererForSitePerProcess`.
The feature name is present in the shipped CEF framework (`strings`).
- Saving: about 20-25 MB of the ~268 MB idle total (about 8-9%). That is the second renderer's
  measured size.
- Evidence: the baseline process list above. In Chromium, `content/browser/renderer_host/
  spare_render_process_host_manager*.cc` keeps one warmed-up renderer for the next navigation.
- Risk: no security or feature impact. The first navigation to a new site (new tab or cross-site
  navigation) pays the renderer start-up cost, typically tens of ms on Apple Silicon.
- Verify: `scripts/measure_memory.sh --runs 5 --chromium-args "--disable-features=SpareRendererForSitePerProcess"`.
  The process count should drop from 6 to 5 and the total by about 24 MB. Then time a cross-site
  navigation, with and without the switch.
- Undo: remove the switch.

**2. Our own Swift objects: nothing worth changing now.** With one tab the UI's own allocations
are lost in the noise (malloc zones ~1.5 MB; the rest sits inside PartitionAlloc with Chromium's).
Favicons are capped at 32 pt (@2x). Re-check this when a multi-tab scenario exists. Things to
watch: `HistoryStore` keeps every entry in memory (`entries`), so memory grows with history size;
per-tab `NSImage` favicons; AI popovers and their view controllers should be released on close.
Verify with Instruments Allocations, opening and closing 20 tabs and the AI popover 20 times.

### Worth doing later (needs design, medium risk)

**3. Our own tab discarding / "memory saver".** Alloy style does not run Chrome's TabManager /
Memory Saver. The `MemorySaver*` strings in the framework belong to the Chrome runtime UI. A
newc-side discard would close the CEF browser of a tab that has been inactive for a long time,
keep its URL, title and favicon in Swift, and recreate the browser when the tab is activated.
- Saving: the whole renderer per discarded tab (≥ 36 MB for our simple article page; real sites
  typically use 100-500 MB) plus its GPU tiles.
- Risk: the page loses form input, scroll position and JS state. Exclude tabs that are playing
  audio, have downloads, have a pending permission prompt, have DevTools open, or have AI work in
  progress. Needs a bridge contract addition (architecture.md first).
- Verify: needs a multi-tab scenario in the script (today the script can open only one tab without
  UI events; a test-only launch argument such as `-newc.openURLs` would be needed).
- Undo: feature flag in Settings.

**4. Back-forward cache size.** BFCache keeps up to 6 previous pages alive in memory by default
(Chromium `BackForwardCache` feature, `cache_size` parameter; `content/browser/renderer_host/
back_forward_cache_impl.cc`; https://web.dev/articles/bfcache). On a desktop with 16 GB this
speed-for-memory trade is usually worth keeping. If a navigation scenario shows large retained
memory, try `--enable-features=BackForwardCache:cache_size/2`. Not measured: the current scenario
does not navigate. Do not use `--disable-back-forward-cache`, because Back/Forward would get much
slower.

### Rejected

| Option | Why rejected |
|---|---|
| `--in-process-gpu` (drops the GPU process, ~43-56 MB, though part of that moves into main) | A GPU or driver crash would take down the whole browser, and GPU work would leave its sandboxed process. |
| `--enable-features=NetworkServiceInProcess2` (drops ~24 MB process) | The network stack would run unsandboxed inside the browser process. That weakens security. |
| `--single-process`, `--no-sandbox`, `--disable-site-isolation-trials`, `--disable-features=SitePerProcess` | They weaken security: renderer sandbox or site isolation. |
| `--renderer-process-limit`, `--process-per-site` | With full site isolation, cross-site pages never share a process anyway. These only add same-site sharing, which gives no measurable benefit at desktop tab counts. (Docs: https://www.chromium.org/developers/design-documents/process-models/) |
| `--js-flags=--lite-mode` | V8 says lite mode saves ~22% of V8 heap but turns off the optimizing compilers, so heavy JS runs much slower (https://v8.dev/blog/v8-lite). That is a capability loss. |
| `--js-flags=--max-old-space-size=…` (heap cap) | Heavy web apps would crash with out-of-memory. |
| HTTP disk/memory cache size (`--disk-cache-size`) | The HTTP cache lives on disk. Its in-memory index is small, so no RAM to gain. Could be revisited for disk use only. |
| `CefSettings` fields (`include/internal/cef_types.h`) | None of them controls memory. The relevant ones are `javascript_flags` (= V8 flags, see above) and `cache_path` (already on disk). |
| Removing `LSEnvironment MallocNanoZone=0` | It comes from cefsimple and is required with PartitionAlloc's malloc shim. Keep it. |

### Open questions / not verified

- The identity of the second renderer as the spare (proposal 1): confirm with the switch.
- `--start-stack-profiler` is on the main-side helpers' command lines (Chromium's sampling
  ThreadProfiler). The cost is probably under 1 MB plus a periodic wake-up, so it matters more for
  CPU and energy than RAM. Find out why CEF enables it and whether it can be turned off cleanly.
- CPU and energy at idle were not measured. A later script could use `powermetrics` or
  `top -l` CPU time.
- Not covered yet: multi-tab scenarios, navigation (BFCache), and long sessions (growth over time).

### Related (security, not memory)

`CefSettings.command_line_args_disabled` is 0. Anyone who launches newc with arguments can pass
Chromium switches, including `--no-sandbox` and `--remote-debugging-port`. That is what makes
`--chromium-args` experiments possible. Consider disabling it in release builds, or filtering
switches in `OnBeforeCommandLineProcessing`, once the experiments are done.
