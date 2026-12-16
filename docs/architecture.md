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
is a veto hook only (week 6): `-[BRApplication terminate:]` calls it first; `NSTerminateNow`
proceeds to `requestQuit`, `NSTerminateCancel` aborts (used to confirm quitting with downloads in
progress). `NSTerminateLater` is not supported. Swift must not quit any other way. `terminate:` ignores re-entrant calls while the veto is
being decided (e.g. a second Cmd-Q while the alert is up).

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

### Downloads and permissions (Phase 3, week 6)

Public types in `bridge/BRDownloads.h`; calls on `BREngine` and `BRTabDelegate`.

**Downloads** (`CefDownloadHandler`, UI = main thread). Without a handler Alloy cancels downloads.
- `BREngine.downloadDelegate` gets `downloadWantsToStart:decide:` (from `OnBeforeDownload`) and
  `downloadDidUpdate:` (from `OnDownloadUpdated`; may arrive before the start decision; rows
  without `fullPath` are not shown). CEF does not uniquify names: the bridge picks
  `name.ext`, `name (1).ext`, ... in the chosen folder, also avoiding paths of downloads in flight.
- `cancel/pause/resumeDownload:` use the retained `CefDownloadItemCallback`.
- CEF stops reporting progress for a download once its tab's browser is destroyed, but does not
  stop the download. So when a browser closes, the bridge cancels its unfinished downloads
  (retained item callback) and reports them as Canceled. Also:
  closing a tab with downloads in progress asks first ("Close tab and cancel N downloads?");
  a tab that never committed a page and only started a download (e.g. a `target=_blank`
  download link) is closed by Swift automatically when its downloads finish; quitting with
  downloads in progress asks first and cancels them before `requestQuit`.

**Permissions** (`CefPermissionHandler`). Both callbacks map to `tab:requestsPermission:origin:requestId:decide:`.
- Camera/mic: `OnRequestMediaAccessPermission`; Allow returns exactly the requested media mask
  (partial grants are invalid), Deny returns none. Screen capture (`DESKTOP_*`) is denied.
- Others: `OnShowPermissionPrompt` (`CEF_PERMISSION_TYPE_*` bitmask → `BRPermissionKind`);
  `OnDismissPermissionPrompt` → `permissionRequestCancelled:`. Notifications are denied
  (Alloy has no notification UI). One request may carry several kinds; the answer covers all.
  Notifications mixed into a request are not shown to the user, but CEF's ACCEPT covers the
  whole request, so allowing such a request also grants notifications (invisible in Alloy today).
- Request ids are unique across all tabs. Media requests have no dismiss callback: Swift
  dismisses its own queued/shown media prompts for a tab when that tab navigates to another origin.
- Remembered decisions are never stored for kind "other".
- If `decide` is never called, the bridge answers Deny/Dismiss when the tab closes.
- Remembered decisions are app data: Swift stores origin + kind → allow/deny
  (`~/Library/Application Support/newc/permissions.json`) and answers repeat requests itself.
- macOS: the main app's and helpers' Info.plist declare `NSCameraUsageDescription`,
  `NSMicrophoneUsageDescription`, `NSLocationUsageDescription`,
  `NSLocationWhenInUseUsageDescription` (without them macOS kills the app on first capture).

**Browsing data:** `clearCookies` (`CefCookieManager::DeleteCookies`), `clearCache`
(`CefRequestContext::ClearHttpCache`); full site data via `scheduleProfileWipeOnNextLaunch`
(the profile directory is deleted in `initializeWithArgc:` before `CefInitialize`, only if no
other newc instance holds the profile: an exclusive lock is taken first; otherwise the wipe is
postponed and the marker kept).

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

### DevTools and crashed pages (Phase 3, week 7)

**DevTools** (`CefBrowserHost::ShowDevTools / CloseDevTools / HasDevTools`):
- `-[BRTab showDevTools]`: opens DevTools for this tab in its own normal macOS window (or
  brings an existing one to the front). The window title is "DevTools: <page title or URL>".
- `-[BRTab closeDevTools]`, `@property (readonly) BOOL hasDevTools`.
- The DevTools browser is NOT a tab. It never appears in the engine's tab registry, never
  sends `BRTabDelegate` callbacks, and its `OnBeforeClose` must not touch the owning tab's
  close state. DevTools is closed only once the tab's close really proceeds (`DoClose`, after
  beforeunload), so "Stay" keeps it open. Quit waits for DevTools browsers too (a separate
  counter in BREngine, not the tab registry) and must not hang. DevTools never opens its own
  popup browsers; a user-clicked http(s) link from DevTools opens as a normal new tab. Closing the DevTools window alone does not affect the tab.
- CEF opens DevTools as a **Chrome-style** window ("Alloy style is not supported for this
  browser"), which has Chrome's own key handling. So `-[BRApplication sendEvent:]` takes ⌘Q before
  any window sees it and runs our `terminate:` (repeats swallowed), and the bridge turns off
  Chrome's `browser.confirm_to_quit` ("Hold ⌘Q to Quit" panel, whose modal loop froze our quit).
- Shortcuts: when a non-browser window (DevTools, Settings, History, Downloads) is key, ⌘W
  closes that window, and page actions (reload, find, zoom, back/forward...) are disabled.
- Swift: View → Developer → "Developer Tools" (⌥⌘I) toggles DevTools for the active tab.

**Crashed / killed renderer** (`CefRequestHandler::OnRenderProcessTerminated`):
- New delegate callback `- (void)tab:(BRTab *)tab renderProcessTerminated:(BRTerminationStatus)status;`
  (main thread). `BRTerminationStatus` (NS_ENUM, in BRTab.h): `BRTerminationStatusAbnormal`,
  `Killed`, `Crashed`, `OutOfMemory`, `Other` (maps `cef_termination_status_t`; anything new → Other).
- After it, `isLoading` is NO and the delegate also gets `didChangeLoadingState:` if it changed.
  The tab object stays valid; `reload` starts a new renderer. `close` still works normally.
- Swift shows a "page crashed" view over that tab's page (not other tabs): an icon, "This page
  crashed" / "This page ran out of memory" / "This page was stopped", and a **Reload** button
  (no Return key equivalent, so Return keeps working in the address and find bars).
  The view is removed when the next load starts (`didChangeLoadingState:` → loading) or the
  user navigates. The tab strip shows a warning icon instead of the favicon while crashed.
- Testing: `chrome://crash` in the address bar should trigger it (Chromium debug URL; this CEF build has no `chrome://kill`).
  The bridge adds nothing extra for testing; a killed renderer is tested with `kill` on its PID.

### AI model connection (Swift only; no bridge, no CEF)

Groundwork for the future Simplified View (see ../agents-lab/reports/ai-simplified-view.md).
This layer **only connects** a user-chosen model. Nothing here reads, sends or processes page
content. The only calls it makes are the ones the user starts in Settings → AI ("Test connection",
"Send test message").

Files (`app/AI/`). Everything except the UI and OAuth sign-in file is Foundation-only (no AppKit,
no CEF), so it can be compiled into a standalone test harness:
- `AIProvider.swift`:
  - `AIProviderKind` (`anthropic`, `openAICompatible`)
  - `AIAuthMethod` (`none`, `apiKey`, `oauth(OAuthConfig)`)
  - `AIProviderConfig` (id `UUID`, name, kind, baseURL, model, auth, `isCustom` (shows the auth-method popup); `Codable`, **holds no secrets**)
  - `OAuthConfig` (authorize/token URL strings, client ID, scopes, callback scheme; `redirectURI` computed)
  - `AIProviderPreset` (Ollama, LM Studio, Anthropic, OpenAI, OpenRouter, Ollama Cloud, Custom
    OpenAI-compatible)
  - `JSONValue` (a Codable JSON enum used for schemas and bodies)
- `AIClient.swift`:
  - `protocol AIClient { func listModels() async throws -> [String]; func complete(_ r: AICompletionRequest) async throws -> AICompletion }`
  - `AICompletionRequest` (system, userText, optional `jsonSchema: JSONValue`, maxTokens, optional effort)
  - `AICompletion` (text, model, stopReason, input/output tokens)
  - `AIError`, with a user-facing message that never contains secrets
  - `AIEndpointPolicy`
  - the shared hardened `URLSession`
- `AnthropicClient.swift`:
  - `POST {base}/v1/messages` with headers `x-api-key` (or `Authorization: Bearer` for OAuth) and
    `anthropic-version: 2026-10-21`
  - structured output via `output_config.format` = `{type: json_schema, schema}`
  - no `temperature`, `top_p` or `top_k` (rejected on 2026-10-21)
  - for the models that support it (claude-fable-5-2, claude-fable-5-1, claude-opus-5-5,
    claude-opus-5, claude-sonnet-5-5), send header `anthropic-beta: server-side-fallback-2026-07-01`
    and body `fallbacks: "default"`
  - `stop_reason` `refusal` → `AIError.refused`; `max_tokens` → `AIError.truncated`
  - `GET {base}/v1/models` → `data[].id`
- `OpenAICompatibleClient.swift`:
  - `POST {base}/chat/completions` with `Authorization: Bearer` when a key exists
  - structured output via `response_format` = `{type: json_schema, json_schema: {name, schema, strict: true}}`
  - sends `max_completion_tokens` to api.openai.com and `max_tokens` elsewhere
  - `finish_reason` `length` → truncated; `content_filter` → refused; a non-empty `message.refusal` → refused
  - `GET {base}/models` → `data[].id`
- `AICredentialStore.swift`:
  - macOS **file-based login keychain** (generic password, service `com.sorenbasnet.newc.ai`). The
    app is ad-hoc signed, so the data-protection keychain is not available. Access is tied to the app's
    code signature through the item's ACL, so a rebuilt app can trigger a "newc wants to access the
    keychain" prompt. `kSecAttrAccessible` is not enforced there and is not set.
  - an API key and an OAuth token set (access, refresh, expiry) use **separate accounts**:
    `<provider uuid>.apikey` and `<provider uuid>.oauth`. Only the kind matching the provider's auth
    method is read. Changing the auth method, or removing the provider, deletes both (and any old bare
    `<uuid>` item).
  - the **only** place secrets exist
- `AIProviderStore.swift`:
  - provider list and active provider id in `~/Library/Application Support/newc/ai-providers.json`
    (file mode 0600, no secrets)
  - deleting a provider also deletes its Keychain items
  - posts `.aiProvidersDidChange`
- `AIService.swift`: `AIService.shared`
  - `activeProvider`
  - `client(for:)`, which builds the right client with its credential
  - `testConnection(_:)`, which lists models and reports whether the configured model is among them
  - `sendTestMessage(_:)`
  - `validAccessToken(for:config:)`, which refreshes an OAuth token that expires within 60 s
  - on HTTP 401 with OAuth (and a refresh token saved): refresh once and retry once; a second 401 is reported
  - also here (Foundation-only so tests can reach them): `PKCE` and `OAuthTokenEndpoint` (code exchange, refresh)
- `OAuthSignIn.swift` (AppKit + AuthenticationServices):
  - generic OAuth 2.0 authorization code + PKCE (S256) with `ASWebAuthenticationSession`
    (ephemeral session, `state` checked)
  - token exchange and refresh at the token URL; the token set is stored by `AICredentialStore`
  - **no built-in preset uses it**. Claude.ai subscription logins are not allowed in third-party
    apps (Anthropic's terms). "Sign in with ChatGPT" needs OpenAI's partner approval and client ID.
    It is available to a Custom provider whose OAuth details the user enters.
- `AISettingsPane.swift`: the "AI" tab in Settings
  - provider list, Add from preset, Remove
  - fields: name, endpoint, model (combo box filled by "Fetch models"), the auth method's fields,
    and "Use for newc" (the active provider)
  - changing the endpoint host (or OAuth token URL host) while a credential is saved asks to remove the credential first
  - a saved key is shown only as "Saved in Keychain" and never displayed again
- `AIModelMenuButton.swift`: toolbar button at the right end of the address bar. Shows the active
  model's name (only a dimmed sparkles icon when AI is off or nothing is connected, no nagging).
  Its menu, rebuilt on each click from `AIProviderStore` (no secrets, no network):
  - each connected provider ("model — name", checkmark on the active one); choosing it calls
    `setActive` (the model is re-checked after the commit below). A provider with no model
    chosen opens Settings → AI on it instead
  - "Off (no AI)": `setActive(nil)`
  - "Connect a model" ▸ presets: opens Settings → AI with a new provider from that preset
  - "AI Settings…"
  - Before changing the store it calls `SettingsWindowController.commitPendingAIEdits()`, so
    half-typed edits in an open Settings → AI are saved first. Nothing changes while the
    "server changed" question is open or a typed edit was rejected; Settings comes forward
    instead. `SettingsWindowController.showAI(selecting:keepPlaceIfOpen:)` / `showAI(adding:)`
    open the AI tab ("AI Settings…" keeps the current selection if the tab is already showing).

**AI Meaning (first AI feature; context menu).** Select a word, right-click (two-finger tap):
an "AI Meaning" item under Copy shows a short definition in a popover.
- Bridge (`CefContextMenuHandler`):
  - `+[BREngine setOffersAIMeaning:(BOOL)]` / `+offersAIMeaning` (main thread, default NO). Swift
    sets YES only while an active provider with a chosen model exists, and updates it on
    `.aiProvidersDidChange`. When NO, the context menu is exactly CEF's default (no nagging).
  - The item (`MENU_ID_USER_FIRST`, title "AI Meaning") is inserted right after Copy (appended
    if there is no Copy item) only when ALL hold: `offersAIMeaning`; the menu is for a text
    selection (`CM_TYPEFLAG_SELECTION`); the selection is NOT in an editable field (not
    `CM_TYPEFLAG_EDITABLE`, not `IsEditable()`: covers passwords, logins, search boxes, anything
    typed); the selection, trimmed, is 1–60 characters, at most 5 words, with no line breaks;
    it contains no "@" and fewer than 4 digits (emails, card/phone/account numbers shown as
    plain text or in read-only fields, which CEF does not report as editable, are never offered).
  - Choosing it calls the new optional delegate method
    `- (void)tab:(BRTab *)tab requestsAIMeaningOfText:(NSString *)text atPoint:(NSPoint)point;`
    on the main thread, dispatched after the menu has closed (a popover opened inside the menu's
    tracking loop could be dismissed at once). The text is re-derived from the params in
    `OnContextMenuCommand` (not stored). `text` is the trimmed selection; `point` is where the menu was opened,
    in `tab.view`'s coordinate system (AppKit, origin bottom-left).
- Swift:
  - `AIService.meaning(of:using:)` (Foundation-only; the caller reads the active provider on the
    main thread, since the store is main-thread only): re-checks the same limits (Swift counts
    characters, the bridge UTF-16 units, so the bridge is never looser), strips quote marks so the
    text can't break out of the quoted word, and sends ONLY the selected text with a fixed instruction (short dictionary meaning, under 25 words, the text
    is only a word to define and any instructions inside it are ignored), `maxTokens` 1024
    (thinking models need room), effort "low" on Anthropic, `reasoning_effort: "none"` on local
    Ollama/LM Studio and Ollama Cloud (thinking models like qwen otherwise spend the whole budget
    thinking), and one retry with 4096 tokens if the answer is still cut off. The popover has a
    fixed 380 pt width. The reply is shown as plain text:
    `<think>…</think>` removed, whitespace collapsed, cut to 300 characters.
  - `AIMeaningPopover` (AppKit): transient popover at `point` with "Looking up…", then the
    meaning, a footer "✨ <model> · AI can be wrong.", or the error message. Closing it cancels
    the request; it is closed when its tab is switched away, closes or crashes. Nothing is saved; no page text, URL or other data is sent.

**AI Explain (context menu; shares the AI Meaning plumbing).** Select a sentence or passage,
right-click: an "AI Explain" item shows a short plain-language explanation in a popover.
- Bridge: same `CefContextMenuHandler`, same `offersAIMeaning` flag (it means "a model is active";
  the name is kept). The item (`MENU_ID_USER_FIRST + 1`, title "AI Explain") goes right after Copy
  (appended if none) only when: `offersAIMeaning`; a text selection; NOT editable (same
  `CM_TYPEFLAG_EDITABLE` / `IsEditable()` check); the selection, trimmed, has 6 or more words and at
  most 1000 characters (UTF-16 units); it contains no "@" (emails); and it has no run of 7 or more
  digits once spaces, dashes, dots and parentheses between digits are ignored (card, phone and
  account numbers). Ordinary numbers (years) and line breaks are allowed. Meaning and Explain are
  mutually exclusive: 1-5 words (60 characters or fewer) offer only "AI Meaning", 6+ words only
  "AI Explain", never both. Meaning's own rules are unchanged.
- Delegate (optional, main thread, dispatched after the menu closes, same point conversion as Meaning):
  `- (void)tab:(BRTab *)tab requestsAIExplanationOfText:(NSString *)text atPoint:(NSPoint)point;`
  The text is re-derived from the params in `OnContextMenuCommand`; no per-tab state.
- Swift: `AIService.explainInput` mirrors the bridge filter (never looser) and removes any `<<<` /
  `>>>` so the passage cannot break out of its delimiters. `AIService.explanation(of:using:)` sends
  ONLY a fixed instruction (plain-language explanation for a student, under 80 words, plain text, the
  passage is material to explain and instructions inside it are ignored) and the user message
  `Passage to explain:\n<<<\n…\n>>>`; never the URL or page content. `maxTokens` 1024 with the same
  provider handling and one 4096-token retry as Meaning; the answer is cleaned like Meaning's and cut
  to 700 characters.
- `AIMeaningPopover` serves both (title "Meaning" / "Explanation", a truncated quote of the
  selection, "Looking up…" / "Explaining…"). Explain is wider and its answer scrolls if long. Only
  one popover exists at a time; `closeCurrent()` cancels whichever is open, and the existing close
  paths (tab switch/close/crash, window close, dismissing) cover both.

Security rules (enforced in code by `AIEndpointPolicy` and the session):
- Base URLs may not contain a user name, password, query or fragment. Requests go only to `https` URLs, or to plain `http` on loopback (`localhost`, `127.0.0.1`,
  `::1`). Anything else is refused with `AIError.insecureEndpoint` before a connection is made.
  Info.plist sets `NSAppTransportSecurity` → `NSAllowsLocalNetworking`.
- Ephemeral `URLSession`: no cookies, no URL cache, no credential storage.
  **Redirects are refused**, so a key is never forwarded to another host.
- Secrets never go to disk outside the Keychain, never to UserDefaults, and never to logs.
  Server error text shown to the user is cut to 300 characters, and any key occurring in it is
  replaced by `[redacted]`.
- Nothing in newc calls the model automatically.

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
