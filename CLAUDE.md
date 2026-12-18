# newc: a custom-UI Chromium browser for macOS

## Stack
- **Engine:** CEF (Chromium Embedded Framework), **Alloy style**, windowed rendering, prebuilt binaries.
- **CEF branch:** LTS **7871** (Chromium 150), macOS arm64 Standard Distribution.
  LTS: supported until Apr 13, 2027; next LTS is 8195 (Chromium 160). Xcode 27 is needed only to
  compile CEF itself, not to build newc against the prebuilt distribution (branches 8078+ still
  accept the 26.x SDK; untested here). Stay on Xcode ≤ 26.3: 26.4.1+ needs macOS Tahoe.
- **UI:** Swift + AppKit, talking to CEF through a thin Objective-C++ bridge.
- **Machine:** macOS 15.6.1, Apple Silicon. **Xcode 26** (full app, not just Command Line Tools).
- **Build tools:** CMake + Ninja (Homebrew), xcodebuild.
- **Plan:** see docs/research.md (why CEF) and the phase timeline in ../agents-lab/timeline.txt.

## Layout
```
CLAUDE.md               this file
.claude/agents/         programmer, reviewer, cef-expert
.claude/settings.json   allowed commands
docs/architecture.md    the bridge interface: the contract all code follows
docs/research.md        background research (embed vs fork, rendering hooks)
scripts/fetch_cef.sh    downloads CEF into third_party/cef (Phase 1)
third_party/cef/        CEF binary distribution (git-ignored)
bridge/                 Objective-C++ wrapper around CEF (only place CEF headers are used by the UI side)
helper/                 C++ CEF helper-process main (native layer; may include CEF headers)
app/                    Swift/AppKit UI
tests/
```

## Rules
- **Swift UI never calls CEF directly. It only uses the bridge interface in docs/architecture.md.**
- Only `bridge/*.mm` and `helper/*.cc` include CEF headers.
- If you need a new capability, add it to docs/architecture.md first, then implement.
- **Never commit third_party/cef or build output** (build/, DerivedData/).
- No Chromium fork work. Rendering changes go through CEF hooks (see docs/research.md).
- Agents do not commit; the main session commits after review.

## Commands
Pinned CEF: **150.0.21+ga61e9a5+chromium-150.0.7871.255** (macosarm64, standard). `scripts/fetch_cef.sh`
resolves the newest stable 7871 build from the official index; override with `CEF_VERSION=<full cef_version>`.
- Fetch CEF (idempotent, sha1-verified, tarball deleted after extract; `third_party/cef/current` symlink): `scripts/fetch_cef.sh`
- Build cefsimple (configure + ninja into `build/cef`; passes `-DCMAKE_POLICY_VERSION_MINIMUM=3.5` for cmake 4.x): `scripts/build_cefsimple.sh`
  - equivalent: `cmake -G Ninja -DPROJECT_ARCH=arm64 -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -S third_party/cef/current -B build/cef && ninja -C build/cef cefsimple`
- Run cefsimple: `open build/cef/tests/cefsimple/Release/cefsimple.app`
- Build app: `scripts/build_app.sh` (CMake+Ninja, out of tree in build/app)
- Run app: `scripts/run_app.sh` (runs `build/app/Release/newc.app/Contents/MacOS/newc`; or `open build/app/Release/newc.app`)
- Signing: `scripts/build_app.sh` signs the whole bundle via `scripts/sign_app.sh` (ad-hoc, or the
  "newc Local Signing" certificate once `scripts/make_signing_cert.sh` has been run; that one-time
  script adds a self-signed cert to the user's login keychain, so only the user runs it)
- Clean: `rm -rf build/`

## Workflow
One task = one branch (`feature/<name>`) → a coder implements → `@reviewer` reviews
the diff → you build and click through the app → main session commits and merges.
Coders: `@systems-dev` for bridge/, CMake and native code; `@frontend-dev` for app/ Swift UI;
`@programmer` for small mixed tasks. `@cef-expert` answers CEF questions (read-only).
Independent tasks may run in parallel when they touch disjoint files.

**Performance division** (goal: as little RAM/CPU as possible without losing any capability):
- `@perf-inspector` runs on EVERY task, after `@reviewer` and before the commit. It is
  read-only and normally answers "No action". Only real, measurable regressions or clearly
  safe wins are fixed; never trade features, security or correctness for memory.
- `@perf-researcher` measures and researches (read-only); `@perf-engineer` implements ONE
  approved change at a time, measures before/after, and reverts it if there is no clear gain.
- Baseline numbers and every kept change (with its measured effect and how to undo it) live
  in docs/performance.md. Measure with `scripts/measure_memory.sh`.
- Doing nothing is the right result when nothing is improvable. Don't force changes.

## Known gotchas
- CEF/Xcode mismatch: if a build fails on SDK errors, switch CEF branch rather than hacking Xcode.
- CEF apps on macOS need separate Helper `.app` bundles inside the main bundle (see cefsimple's CMake).
