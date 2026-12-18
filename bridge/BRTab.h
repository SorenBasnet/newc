// Public bridge header: plain Objective-C, no C++ or CEF types (Swift imports it).
// Contract: docs/architecture.md, "Tabs" and "Callbacks".
#import <AppKit/AppKit.h>
#import "BRDownloads.h"

NS_ASSUME_NONNULL_BEGIN

@class BRTab;

/// Why a page's renderer process went away (CefRequestHandler::OnRenderProcessTerminated).
typedef NS_ENUM(NSInteger, BRTerminationStatus) {
  BRTerminationStatusAbnormal,     // non-zero exit status
  BRTerminationStatusKilled,       // SIGKILL or task manager kill
  BRTerminationStatusCrashed,      // segmentation fault
  BRTerminationStatusOutOfMemory,  // out of memory
  BRTerminationStatusOther,        // anything else (launch failure, unknown future values)
};

/// Readable text of a page's main frame (see docs/architecture.md, "Page text").
@interface BRPageText : NSObject
/// Whitespace-normalized text, at most 20,000 characters. EMPTY whenever `hasSensitiveForm` or `checkFailed` is YES.
@property (nonatomic, readonly, copy) NSString *text;
@property (nonatomic, readonly, copy) NSString *title;
/// The text was cut at the 20,000-character cap.
@property (nonatomic, readonly) BOOL truncated;
/// A login, password, payment or editable field (or a login/checkout address) was found: no text.
@property (nonatomic, readonly) BOOL hasSensitiveForm;
/// The page could not be checked (timeout, DevTools error, parse failure): fails closed, no text.
@property (nonatomic, readonly) BOOL checkFailed;
@end

/// All callbacks arrive on the main thread.
@protocol BRTabDelegate <NSObject>
@optional
/// The user chose "AI Meaning" in the page context menu. |text| is the trimmed selection;
/// |point| is where the menu was opened, in tab.view's coordinates (AppKit, bottom-left origin).
- (void)tab:(BRTab *)tab requestsAIMeaningOfText:(NSString *)text atPoint:(NSPoint)point;
/// The user chose "AI Explain" (a selection of 6+ words, up to 1000 characters). Same |point| rules.
- (void)tab:(BRTab *)tab requestsAIExplanationOfText:(NSString *)text atPoint:(NSPoint)point;
/// The user chose "AI Translate" (any selection of 1+ words, up to 1000 characters, same privacy filters as Explain). Same |point| rules.
- (void)tab:(BRTab *)tab requestsAITranslationOfText:(NSString *)text atPoint:(NSPoint)point;
/// The user chose "AI Summarize Page" (anywhere outside an editable field, on an http(s) page).
- (void)tab:(BRTab *)tab requestsAISummaryAtPoint:(NSPoint)point;
- (void)tab:(BRTab *)tab didChangeTitle:(NSString *)title;
- (void)tab:(BRTab *)tab didChangeURL:(NSURL *)url NS_SWIFT_NAME(tab(_:didChangeURL:));
- (void)tab:(BRTab *)tab didChangeLoadProgress:(double)progress;   // 0.0 - 1.0
- (void)tab:(BRTab *)tab didChangeLoadingState:(BOOL)isLoading;     // canGoBack/canGoForward updated too
/// New page icon, or nil when the page has none (show a default icon).
- (void)tab:(BRTab *)tab didChangeFavicon:(nullable NSImage *)favicon;
/// A key-down is about to go to the page. Return YES if the app handled it (e.g. a reserved
/// browser shortcut such as Cmd-T / Cmd-W / Ctrl-Tab); the page then never sees it.
/// Return NO (or don't implement) to let the page have it first.
- (BOOL)tab:(BRTab *)tab shouldHandleKeyEquivalent:(NSEvent *)event;
/// The page asked for a new tab (link with target=_blank, Cmd-click, or window.open after a
/// user click). The bridge has cancelled CEF's own popup; Swift should open `url` in a new tab,
/// selected unless `background` is YES. Never called without a user gesture.
- (void)tab:(BRTab *)tab requestsNewTabWithURL:(NSURL *)url inBackground:(BOOL)background;
/// Find-in-page results for the current search (CefFindHandler::OnFindResult).
/// `activeMatch` is 1-based (0 = none). `finalUpdate` is YES when counting is complete.
- (void)tab:(BRTab *)tab didUpdateFindResults:(NSInteger)matchCount activeMatch:(NSInteger)activeMatch finalUpdate:(BOOL)finalUpdate;
/// A site asks for permission (camera/mic via OnRequestMediaAccessPermission, the rest via
/// OnShowPermissionPrompt). `origin` is the requesting origin, e.g. https://meet.example.com.
/// Call `decide` exactly once, now or later. Not implemented → denied.
/// Notifications and screen capture are denied by the bridge without asking.
- (void)tab:(BRTab *)tab requestsPermission:(BRPermissionKind)kinds origin:(NSString *)origin
  requestId:(uint64_t)requestId decide:(void (^)(BRPermissionDecision decision))decide;
/// The request went away without an answer (navigation, tab closed): remove its prompt.
/// A late call to its `decide` block is ignored.
- (void)tab:(BRTab *)tab permissionRequestCancelled:(uint64_t)requestId;
/// The page's renderer process crashed or was killed. The tab stays valid; isLoading is NO
/// (didChangeLoadingState: follows if it changed). reload starts a new renderer; close still works.
- (void)tab:(BRTab *)tab renderProcessTerminated:(BRTerminationStatus)status;
/// A close was cancelled by the page's beforeunload prompt ("Stay"). The tab is open and usable.
- (void)tabDidCancelClose:(BRTab *)tab;
/// The browser is fully destroyed. Swift may release the tab now.
- (void)tabDidClose:(BRTab *)tab;
@end

@interface BRTab : NSObject

/// Creates the host view. The browser itself is created once `view` is in a window;
/// calls made before then are queued.
- (instancetype)initWithURL:(NSURL *)url delegate:(nullable id<BRTabDelegate>)delegate NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, weak, nullable) id<BRTabDelegate> delegate;

/// Host view for the page. Swift adds it to its hierarchy and sizes it.
@property (nonatomic, readonly) NSView *view;

@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy, nullable) NSURL *url;
@property (nonatomic, readonly) double loadProgress;
@property (nonatomic, readonly) BOOL isLoading;
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly) BOOL canGoForward;
/// Current page icon (nil until one is loaded, and reset to nil on each new page).
@property (nonatomic, readonly, nullable) NSImage *favicon;
/// Zoom as a percentage (100 = default). KVO-compliant; updated after zoom calls.
@property (nonatomic, readonly) double zoomPercent;

- (void)navigateTo:(NSURL *)url;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)stopLoading;

/// Give keyboard focus to the page (e.g. after Enter in the address bar).
- (void)focus;

/// Find in page. Call again with the same text and findNext:YES for the next/previous match.
- (void)findText:(NSString *)text forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext;
/// End the find session; clears highlights. `clearSelection` also deselects the active match.
- (void)stopFinding:(BOOL)clearSelection;

/// Zoom (CefBrowserHost::Zoom; per-site zoom is Chromium's default behaviour).
- (void)zoomIn;
- (void)zoomOut;
- (void)resetZoom;

/// DevTools for this page in its own top-level window (brought to the front if already open).
/// The DevTools browser is not a tab: no delegate callbacks, never in the tab registry. Closing
/// the tab (or quitting) closes it first; closing only the DevTools window leaves the tab alone.
/// Queued until the browser exists.
- (void)showDevTools;
- (void)closeDevTools;
@property (nonatomic, readonly) BOOL hasDevTools;

/// Reads the main frame's text without injecting script. Pages with password or payment-card
/// fields give `hasSensitiveForm`, pages that cannot be checked give `checkFailed`; both have no
/// text. Non-http(s) main-frame URLs give nil. `completion` is
/// called exactly once on the main thread: nil if the tab closed, crashed or navigated meanwhile.
- (void)readablePageTextWithCompletion:(void (^)(BRPageText *_Nullable result))completion;

/// Begin closing. The tab is gone once the delegate receives tabDidClose:.
/// Mandatory: the bridge keeps every tab alive until it is closed (quit waits for all tabs).
/// If the page cancels the close (beforeunload "Stay"), the tab stays fully usable and
/// close may be called again.
- (void)close;

@end

NS_ASSUME_NONNULL_END
