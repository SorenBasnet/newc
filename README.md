<p align="center">
  <img src="docs/images/newc-icon.png" width="128" alt="newc icon">
</p>

<h1 align="center">newc</h1>

<p align="center">
  A quiet, private browser for macOS, with AI that only shows up when you ask for it.
</p>

---

newc runs on the same engine as Chrome, so every site works, but the window around it
is its own. Out of the way while you read. There when you need it.

## What it does

**Focus mode.** The toolbar disappears. All that's left is a slim row of tab names.
Move your mouse to the top and the controls slide back in. Light and dark, following your Mac.

**Right-click AI.** Select a word and get its meaning. Select a paragraph and get it
explained or translated. Right-click a page and get a summary. Bring your own model:
Claude, OpenAI-compatible APIs, or a local one through Ollama.

**Private by default.**
- Pages with logins, passwords or payment forms are never sent to an AI.
- No model connected means no AI at all.
- API keys live in your macOS Keychain.
- newc has no servers and collects nothing.

**The usual stuff, done properly.** Tabs, history, downloads, find in page, zoom,
per-site camera, mic and location permissions, crash recovery for a tab that dies.

## Status

Early and in active development. It's a daily-driver experiment, not a finished product
yet. Apple Silicon Macs only for now.

Coming up: profiles (School, Personal…) that stay on your Mac, a Focus-style new tab page,
and an AI view that rearranges cluttered pages into something readable.

## Build it

Developed on macOS 15 with Xcode 26 (stay on ≤ 26.3), and CMake + Ninja (`brew install cmake ninja`).

```sh
scripts/fetch_cef.sh     # downloads the pinned CEF build (checksum-verified)
scripts/build_app.sh     # builds and signs build/app/Release/newc.app
scripts/run_app.sh       # runs it
```

Tests:

```sh
tests/ai/run_ai_tests.sh
tests/ai/run_simplified_tests.sh
tests/bridge/run_scan_rules_test.sh
```

## How it's put together

```
app/       Swift + AppKit: everything you see
bridge/    Objective-C++: the only code that talks to the engine
helper/    the helper processes Chromium needs (renderer, GPU…)
docs/      architecture, research, performance notes
```

newc embeds Chromium through [CEF](https://github.com/chromiumembedded/cef)
(branch 7871, Chromium 150 LTS). The Swift UI never touches CEF directly; it only
calls a small bridge. That keeps the UI clean and makes the engine replaceable later.
The details are in [`docs/architecture.md`](docs/architecture.md).

Memory and CPU are measured on every change (`scripts/measure_memory.sh`, baselines in
[`docs/performance.md`](docs/performance.md)). A feature has to earn its RAM.

## License

Not chosen yet. Until there is one, all rights reserved.
