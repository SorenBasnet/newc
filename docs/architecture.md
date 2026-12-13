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

### Engine lifecycle

| Call | Meaning |
|---|---|
| `+[BREngine startWithArgc:argv:]` | Initialise CEF. Called once from `main` before `NSApplicationMain`. Returns `NO` in helper subprocesses, which must exit. |
| `+[BREngine shutdown]` | Shut CEF down. Called once from `applicationWillTerminate:`, after all tabs are closed. |

### Tabs

A tab is a `BRTab` object owned by Swift. It owns one CEF browser internally.

| Call | Meaning |
|---|---|
| `-[BRTab initWithURL:delegate:]` (`createTab`) | Create a browser and start loading the URL. |
| `tab.view` | The `NSView` hosting the page. Swift places it in its own view hierarchy. |
| `-navigateTo:` (`navigate`) | Load a URL (`NSURL`). |
| `-goBack` / `-goForward` | History navigation. No-op if not possible. |
| `-reload` | Reload the current page. |
| `-close` | Begin closing. The tab is gone once the delegate gets `tabDidClose:`. |
| `canGoBack`, `canGoForward`, `isLoading` | Read-only state, KVO-compliant. |

### Callbacks (`BRTabDelegate`)

All callbacks are delivered on the **main thread**. The bridge is responsible for
hopping from CEF threads to the main thread.

| Callback | When |
|---|---|
| `tab:didChangeTitle:` (`onTitleChanged`) | Page title changed. |
| `tab:didChangeURL:` (`onURLChanged`) | Committed URL changed (navigation, history, redirects). |
| `tab:didChangeLoadProgress:` (`onLoadProgress`) | `double` 0.0–1.0. |
| `tabDidClose:` | The underlying browser is fully destroyed; Swift may release the tab. |

## Rules for implementers

- CEF objects (`CefRefPtr<...>`) live only inside `.mm` files in `bridge/`.
- The bridge holds the delegate **weakly** to avoid Swift ↔ Obj-C++ retain cycles.
- Never call CEF browser methods off the CEF UI thread; on macOS that is the main thread.
- Closing: follow CEF's `DoClose` / `OnBeforeClose` sequence; don't free a tab before `tabDidClose:`.
- Growing the interface (favicons, downloads, permissions, DevTools...) is fine: add it here
  first, then implement. This file is the source of truth.
