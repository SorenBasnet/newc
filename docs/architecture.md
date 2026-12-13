# Architecture

## Layers

```
app/      Swift / AppKit UI          (window, tab strip, address bar, menus)
            │  calls only the bridge interface below
bridge/   Objective-C++ (.h / .mm)   (the ONLY code that includes CEF headers)
            │
third_party/cef/   prebuilt CEF, Alloy style, windowed rendering
```

**The rule:** Swift never imports, links against, or names a CEF type. Everything
crosses the bridge as Foundation/AppKit types (`NSString`, `NSURL`, `NSView`,
`NSInteger`, `double`, blocks/delegates). This boundary is what lets us later swap
CEF for another engine (or a thin Chromium fork) without rewriting the UI
(see docs/research.md, "Stage 2: draw an OWL-shaped boundary").

## The bridge interface (the contract)

Exposed to Swift through a plain Objective-C header (no C++ in the public header,
so Swift can import it via the bridging header).

### Engine lifecycle (decided in Phase 2)

**Message loop:** CEF owns the loop via `CefRunMessageLoop()` (as in cefsimple). Swift never
calls `NSApplicationMain`, `NSApp.run()`, `@main` or `@NSApplicationMain`; the app entry is a
top-level `app/main.swift`. (`multi_threaded_message_loop` is unsupported on macOS;
`external_message_pump` is possible later if we ever need to own the run loop.)

**App class:** `BRApplication` (bridge, Objective-C++) subclasses `NSApplication` and implements
`CefAppProtocol` (`isHandlingSendEvent`, `sendEvent:` with `CefScopedSendingEvent`). Its
`terminate:` does not exit; it calls `+[BREngine requestQuit]`. It must be the first AppKit
object created. Info.plist `NSPrincipalClass` = `BRApplication`.

**Required sequence in `main.swift`:**
```swift
guard BREngine.loadFramework() else { exit(1) }            // CefScopedLibraryLoader::LoadInMain
_ = BRApplication.shared                                  // first AppKit touch
let appDelegate = AppDelegate(); NSApp.delegate = appDelegate   // keep strong ref
guard BREngine.initialize(withArgc: CommandLine.argc,
                          argv: CommandLine.unsafeArgv) else { exit(1) }   // CefInitialize
BREngine.runMessageLoop()                                 // blocks until quit
BREngine.shutdown()                                       // CefShutdown
```

| Call | Meaning |
|---|---|
| `+[BREngine loadFramework]` | Load the CEF framework (loader lives until process exit). `NO` = fatal. |
| `+[BREngine initializeWithArgc:argv:]` | `CefInitialize` (Alloy, sandbox per build flag). `NO` = fatal. |
| `+[BREngine runMessageLoop]` | `CefRunMessageLoop()`. Returns after quit. |
| `+[BREngine shutdown]` | `CefShutdown()`. Only after `runMessageLoop` returns. |
| `+[BREngine requestQuit]` | Quit flow (Cmd-Q, last window closed). Closes every live tab (`CloseBrowser(false)`); when the last one reaches `OnBeforeClose`, calls `CefQuitMessageLoop()`. With no tabs open, quits immediately. Safe to call repeatedly: each call re-issues close on tabs still alive (needed after a beforeunload "Stay"); the loop is quit at most once. Each tab still sends `tabDidClose:`. |

**Quit sequence:** Cmd-Q → `-[BRApplication terminate:]` → `+[BREngine requestQuit]` →
`CloseBrowser` on all tabs → `DoClose` → `OnBeforeClose` → `tabDidClose:` →
last one → `CefQuitMessageLoop()` → `runMessageLoop` returns → `shutdown`.
The bridge tracks live tabs itself; Swift does not have to.
If a page cancels the close (beforeunload dialog, user clicks "Stay"), the quit is abandoned:
the tab stays usable and a later Cmd-Q / close starts the flow again. Tabs created while a quit
is in progress are closed immediately.

**`DoClose` returns `true`** (decided in Phase 2): the bridge tears down the CEF child view
itself (removed from its host view, deferred to the next main-queue turn). Returning `false`
makes CEF send `performClose:` to the NSWindow, which is wrong for us: a window may hold
several tabs, and closing a tab must not close its window (it also hung the quit flow). `applicationShouldTerminate:`
is never reached and Swift must not implement a competing quit path.

### Tabs

A tab is a `BRTab` object owned by Swift. It owns one CEF browser internally.

| Call | Meaning |
|---|---|
| `-[BRTab initWithURL:delegate:]` (`createTab`) | Create the tab and its host `view`. The CEF browser is created (async, `CefBrowserHost::CreateBrowser` with `SetAsChild(view)` and `CEF_RUNTIME_STYLE_ALLOY`) once `view` is in a window; navigation calls made before the browser exists are queued. |
| `tab.view` | The `NSView` hosting the page. Swift places it in its own view hierarchy and sizes it (Auto Layout or frame); the bridge keeps the CEF child view filling it. |
| `-navigateTo:` (`navigate`) | Load a URL (`NSURL`). |
| `-goBack` / `-goForward` | History navigation. No-op if not possible. |
| `-reload` / `-stopLoading` | Reload or stop the current page. |
| `-findText:forward:matchCase:findNext:` / `-stopFinding:` | Find in page (`CefBrowserHost::Find` / `StopFinding`). |
| `-zoomIn` / `-zoomOut` / `-resetZoom`, `zoomPercent` | `CefBrowserHost::Zoom(CEF_ZOOM_COMMAND_*)`; `zoomPercent` derived from `GetZoomLevel()` (percent = 100 × 1.2^level), refreshed after zoom calls and page loads. |
| `-focus` | Give keyboard focus to the page (`CefBrowserHost::SetFocus`). |
| `-close` | Mandatory before release; begin closing. The tab is gone once the delegate gets `tabDidClose:`. |
| `canGoBack`, `canGoForward`, `isLoading` | Read-only state, KVO-compliant. |

### Callbacks (`BRTabDelegate`)

All callbacks are delivered on the **main thread**. The bridge is responsible for
hopping from CEF threads to the main thread.

| Callback | When |
|---|---|
| `tab:didChangeTitle:` (`onTitleChanged`) | Page title changed. |
| `tab:didChangeURL:` (`onURLChanged`) | Committed URL changed (navigation, history, redirects). |
| `tab:didChangeLoadProgress:` (`onLoadProgress`) | `double` 0.0–1.0. |
| `tab:didChangeFavicon:` | Page icon loaded (`NSImage`, up to 32pt, @2x when available) or `nil` when a new page has none. From `OnFaviconURLChange` → `CefBrowserHost::DownloadImage(is_favicon=true)`; a result arriving for an outdated page is dropped. |
| `tab:shouldHandleKeyEquivalent:` | Before a key-down reaches the page (`CefKeyboardHandler::OnPreKeyEvent`, `os_event` → `NSEvent`). Swift returns YES for reserved browser shortcuts it handled; the page never sees them. Other keys go to the page; unhandled ones still reach the main menu as before. |
| `tab:didChangeLoadingState:` | After `isLoading` / `canGoBack` / `canGoForward` change (`OnLoadingStateChange`). Read the properties. |
| `tab:requestsNewTabWithURL:inBackground:` | `OnBeforePopup` with a user gesture and a real URL: the CEF popup is cancelled and Swift opens a new tab (background for `CEF_WOD_NEW_BACKGROUND_TAB`, e.g. Cmd-click). The new tab has no `window.opener` link to the page (known limitation; some sign-in popups that message their opener won't work). Popups without a user gesture or to `about:blank` stay blocked. |
| `tab:didUpdateFindResults:activeMatch:finalUpdate:` | Find-in-page results (`CefFindHandler::OnFindResult`), main thread. |
| `tabDidCancelClose:` | A close (tab close or quit) was cancelled by the user choosing "Stay" in the beforeunload prompt. The tab stays open; Swift must treat it as not closing again. |
| `tabDidClose:` | The underlying browser is fully destroyed; Swift may release the tab. |

Swift name of the URL callback: `tab(_:didChangeURL:)`.

### History (Phase 3)

History is app data, not engine state: Swift records visits from `tab:didChangeURL:` +
`tab:didChangeTitle:` and stores them itself (`~/Library/Application Support/newc/history.json`).
No bridge API is needed. Recently closed tabs (Cmd-Shift-T) are also Swift-only.

### Multiple tabs (Phase 3)

- A window holds any number of `BRTab`s. Swift owns the tab list, order and which tab is active.
- **Switching tabs:** every tab's `view` stays in the window's view hierarchy (so its browser is
  created and keeps running); background tabs are hidden with `view.isHidden = true` and the
  active one shown and given `focus`. `CefBrowserHost::WasHidden` is not used: it is for
  windowless rendering only. Chromium sees hidden NSViews as occluded.
- **Closing a tab:** Swift calls `close`, keeps the tab until `tabDidClose:`, then removes its
  view. A beforeunload "Stay" leaves the tab open. Closing the last tab closes the window.
- **Quit / window close button:** unchanged; `NSApp.terminate` → `requestQuit` closes every tab.

## Rules for implementers

- CEF objects (`CefRefPtr<...>`) live only inside `.mm` files in `bridge/` and `helper/`.
- `helper/` (the helper-process main, C++) may include CEF headers; it is native-layer code, not UI.
- Public headers (`bridge/BR*.h`, included by the Swift bridging header) are plain Objective-C:
  no C++, no CEF types.
- The bridge holds the delegate **weakly** to avoid Swift ↔ Obj-C++ retain cycles.
- Never call CEF browser methods off the CEF UI thread; on macOS that is the main thread.
- CEF handler mapping: title `OnTitleChange`; URL `OnAddressChange` (main frame only); progress
  `OnLoadingProgressChange`; state `OnLoadingStateChange`; lifetime `OnAfterCreated`/`DoClose`/`OnBeforeClose`;
  popups (`OnBeforePopup`) are cancelled in Phase 2; only user-gesture popups with a real
  (non-`about:blank`) URL are loaded in the same tab.
- Closing: follow CEF's `DoClose` / `OnBeforeClose` sequence; don't free a tab before `tabDidClose:`.
- Growing the interface (favicons, downloads, permissions, DevTools...) is fine: add it here
  first, then implement. This file is the source of truth.
