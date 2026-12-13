# newc: a custom-UI Chromium browser for macOS

## Stack
- **Engine:** CEF (Chromium Embedded Framework), **Alloy style**, windowed rendering, prebuilt binaries.
- **CEF branch:** LTS **7871** (Chromium 150), macOS arm64 Standard Distribution.
  Chosen because newer branches need Xcode 27, which this machine's macOS 15.6.1 can't run.
  Change only together with the Xcode version below.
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
scripts/fetch_cef.sh    downloads CEF into third_party/cef (Phase 1, not written yet)
third_party/cef/        CEF binary distribution (git-ignored)
bridge/                 Objective-C++ wrapper around CEF (only place CEF headers are used)
app/                    Swift/AppKit UI
tests/
```

## Rules
- **Swift UI never calls CEF directly. It only uses the bridge interface in docs/architecture.md.**
- Only `bridge/*.mm` includes CEF headers.
- If you need a new capability, add it to docs/architecture.md first, then implement.
- **Never commit third_party/cef or build output** (build/, DerivedData/).
- No Chromium fork work. Rendering changes go through CEF hooks (see docs/research.md).
- Agents do not commit; the main session commits after review.

## Commands
Not established yet. Phase 1 fills these in with exact, copy-pasteable commands.
- Fetch CEF: `scripts/fetch_cef.sh` (TODO)
- Build cefsimple: TODO
- Build app: TODO
- Run app: TODO
- Clean: `rm -rf build/`

## Workflow
One task = one branch (`feature/<name>`) → `@programmer` implements → `@reviewer` reviews
the diff → you build and click through the app → main session commits and merges.

## Known gotchas
- CEF/Xcode mismatch: if a build fails on SDK errors, switch CEF branch rather than hacking Xcode.
- CEF apps on macOS need separate Helper `.app` bundles inside the main bundle (see cefsimple's CMake).
