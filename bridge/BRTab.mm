#import "BRTab.h"
#import "BRInternal.h"

#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_jsdialog_handler.h"
#include "include/wrapper/cef_helpers.h"

typedef NS_ENUM(NSInteger, BRTabState) {
  BRTabStateNotCreated,  // no browser requested yet (view not in a window)
  BRTabStateCreating,    // CreateBrowser called, OnAfterCreated not yet seen
  BRTabStateCreated,
  BRTabStateClosing,     // CloseBrowser called, waiting for OnBeforeClose
  BRTabStateClosed,
};

@class BRTab;

// Host view: tells the tab when it gets a window so the browser can be created.
@interface BRHostView : NSView
@property (nonatomic, weak) BRTab *tab;
@end

@interface BRTab ()
@property (nonatomic, readwrite, copy) NSString *title;
@property (nonatomic, readwrite, copy, nullable) NSURL *url;
@property (nonatomic, readwrite) double loadProgress;
@property (nonatomic, readwrite) BOOL isLoading;
@property (nonatomic, readwrite) BOOL canGoBack;
@property (nonatomic, readwrite) BOOL canGoForward;
- (void)br_hostViewDidMoveToWindow;
- (void)br_afterCreated:(CefRefPtr<CefBrowser>)browser;
- (void)br_beforeClose;
- (void)br_titleChanged:(NSString *)title;
- (void)br_addressChanged:(NSString *)url;
- (void)br_progressChanged:(double)progress;
- (void)br_loadingState:(BOOL)loading back:(BOOL)back forward:(BOOL)forward;
- (void)br_popupToURL:(NSString *)url;
- (void)br_unloadDialogWithCallback:(CefRefPtr<CefJSDialogCallback>)callback;
- (void)br_closeCancelled;
@end

@interface BRTab (Focus)
- (void)focus;
@end

@implementation BRHostView
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder {
  // Forward keyboard focus to the page on the next turn, so CEF's own
  // makeFirstResponder: on its child view isn't nested inside this one.
  __weak BRHostView *weakSelf = self;
  dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tab focus]; });
  return YES;
}
- (void)viewDidMoveToWindow {
  [super viewDidMoveToWindow];
  if (self.window) [self.tab br_hostViewDidMoveToWindow];
}
@end

namespace {

// Client holds the tab weakly. The engine registry keeps the tab alive until OnBeforeClose.
class BRClient : public CefClient,
                 public CefLifeSpanHandler,
                 public CefDisplayHandler,
                 public CefLoadHandler,
                 public CefJSDialogHandler {
 public:
  explicit BRClient(BRTab* tab) : tab_(tab) {}

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }

  // CefJSDialogHandler: show our own "leave page?" prompt so we learn whether the user cancelled
  // the close (Stay). Other dialogs use CEF defaults.
  bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser>, const CefString&, bool,
                            CefRefPtr<CefJSDialogCallback> callback) override {
    CEF_REQUIRE_UI_THREAD();
    BRTab* tab = tab_;
    if (!tab) return false;
    [tab br_unloadDialogWithCallback:callback];
    return true;
  }

  // CefLifeSpanHandler
  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int,
                     const CefString& target_url, const CefString&,
                     CefLifeSpanHandler::WindowOpenDisposition, bool user_gesture,
                     const CefPopupFeatures&, CefWindowInfo&,
                     CefRefPtr<CefClient>&, CefBrowserSettings&,
                     CefRefPtr<CefDictionaryValue>&, bool*) override {
    CEF_REQUIRE_UI_THREAD();
    NSString* url = Str(target_url);
    BRTab* tab = tab_;
    if (tab && user_gesture && url.length && ![url isEqualToString:@"about:blank"]) {
      __weak BRTab* weakTab = tab;
      dispatch_async(dispatch_get_main_queue(), ^{ [weakTab br_popupToURL:url]; });
    }
    return true;  // cancel the popup
  }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    [tab_ br_afterCreated:browser];
  }

  // The browser lives in a child view of a window we do not own, so the default (performClose: on
  // that window) would be wrong. Return true and tear down the child view ourselves; CEF then
  // proceeds to OnBeforeClose.
  bool DoClose(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    NSView* child = (__bridge NSView*)browser->GetHost()->GetWindowHandle();
    // Deferred so CEF's call stack unwinds before the view goes away.
    dispatch_async(dispatch_get_main_queue(), ^{ [child removeFromSuperview]; });
    return true;
  }

  void OnBeforeClose(CefRefPtr<CefBrowser>) override {
    CEF_REQUIRE_UI_THREAD();
    [tab_ br_beforeClose];
    tab_ = nil;
  }

  // CefDisplayHandler
  void OnTitleChange(CefRefPtr<CefBrowser>, const CefString& title) override {
    [tab_ br_titleChanged:Str(title)];
  }

  void OnAddressChange(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame,
                       const CefString& url) override {
    if (frame->IsMain()) [tab_ br_addressChanged:Str(url)];
  }

  void OnLoadingProgressChange(CefRefPtr<CefBrowser>, double progress) override {
    [tab_ br_progressChanged:progress];
  }

  // CefLoadHandler
  void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool isLoading, bool canGoBack,
                            bool canGoForward) override {
    [tab_ br_loadingState:isLoading back:canGoBack forward:canGoForward];
  }

 private:
  static NSString* Str(const CefString& s) {
    return [NSString stringWithUTF8String:s.ToString().c_str()] ?: @"";
  }

  __weak BRTab* tab_;
  IMPLEMENT_REFCOUNTING(BRClient);
  DISALLOW_COPY_AND_ASSIGN(BRClient);
};

}  // namespace

@implementation BRTab {
  BRHostView *_hostView;
  CefRefPtr<CefBrowser> _browser;
  BRTabState _state;
  BOOL _closeRequested;
  BOOL _unloadDialogPending;
  BOOL _closeAfterDialog;  // close requested while a (navigation) beforeunload dialog was up
  NSURL *_initialURL;
  NSMutableArray<void (^)(void)> *_queued;
}

- (NSView *)view { return _hostView; }

- (instancetype)initWithURL:(NSURL *)url delegate:(id<BRTabDelegate>)delegate {
  if ((self = [super init])) {
    _delegate = delegate;
    _initialURL = url;
    _title = @"";
    _queued = [NSMutableArray array];
    _hostView = [[BRHostView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
    _hostView.tab = self;
    _hostView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    if ([BREngine isQuitting]) {
      // Created during quit: never creates a browser, closes asynchronously.
      _closeRequested = YES;
      dispatch_async(dispatch_get_main_queue(), ^{ [self finishClose]; });
    } else {
      [BREngine registerTab:self];
    }
  }
  return self;
}

#pragma mark - Browser creation

- (void)br_hostViewDidMoveToWindow {
  if (_state != BRTabStateNotCreated) return;
  if (_closeRequested || [BREngine isQuitting]) {
    [self finishClose];
    return;
  }
  _state = BRTabStateCreating;
  NSRect b = _hostView.bounds;
  CefWindowInfo info;
  info.SetAsChild((__bridge void *)_hostView,
                  CefRect((int)b.origin.x, (int)b.origin.y, (int)b.size.width, (int)b.size.height));
  info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
  CefBrowserSettings settings;
  CefString url(_initialURL.absoluteString.UTF8String ?: "about:blank");
  CefRefPtr<BRClient> client(new BRClient(self));
  if (!CefBrowserHost::CreateBrowser(info, client, url, settings, nullptr, nullptr)) {
    _state = BRTabStateNotCreated;  // still closable; close fires tabDidClose:
    NSLog(@"BRTab: error: CefBrowserHost::CreateBrowser failed for %@", _initialURL);
  }
}

- (void)br_afterCreated:(CefRefPtr<CefBrowser>)browser {
  _browser = browser;
  NSView *child = (__bridge NSView *)browser->GetHost()->GetWindowHandle();
  child.frame = _hostView.bounds;
  child.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  browser->GetHost()->WasResized();
  if (_closeRequested || [BREngine isQuitting]) {
    _state = BRTabStateClosing;
    browser->GetHost()->CloseBrowser(false);
    [_queued removeAllObjects];
    return;
  }
  _state = BRTabStateCreated;
  NSArray *queued = [_queued copy];
  [_queued removeAllObjects];
  for (void (^action)(void) in queued) action();
}

- (void)br_beforeClose {
  _browser = nullptr;
  [self finishClose];
}

// Final teardown: notify the delegate and drop the registry's reference.
- (void)finishClose {
  if (_state == BRTabStateClosed) return;
  _state = BRTabStateClosed;
  [_queued removeAllObjects];
  _hostView.tab = nil;
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tabDidClose:)]) [d tabDidClose:self];
  [BREngine unregisterTab:self];  // may release the last strong reference to self
}

#pragma mark - Public API

// Run now if the browser exists, otherwise queue until OnAfterCreated.
- (void)whenReady:(void (^)(CefRefPtr<CefBrowser>))action {
  if (_state == BRTabStateClosed || (_closeRequested && _state != BRTabStateClosing)) return;
  // Closing with a live browser means a close may still be cancelled (beforeunload): keep working.
  if ((_state == BRTabStateCreated || _state == BRTabStateClosing) && _browser) {
    action(_browser);
    return;
  }
  __weak BRTab *weakSelf = self;
  [_queued addObject:^{
    BRTab *s = weakSelf;
    if (s && s->_browser) action(s->_browser);
  }];
}

- (void)navigateTo:(NSURL *)url {
  if (_state == BRTabStateClosed) return;
  if (_state == BRTabStateNotCreated) {
    _initialURL = url;  // used when the browser is created
    return;
  }
  [_queued removeAllObjects];  // only the latest navigation matters
  NSString *s = url.absoluteString;
  [self whenReady:^(CefRefPtr<CefBrowser> b) {
    b->GetMainFrame()->LoadURL(CefString(s.UTF8String));
  }];
}

- (void)goBack {
  [self whenReady:^(CefRefPtr<CefBrowser> b) { if (b->CanGoBack()) b->GoBack(); }];
}

- (void)goForward {
  [self whenReady:^(CefRefPtr<CefBrowser> b) { if (b->CanGoForward()) b->GoForward(); }];
}

- (void)reload {
  [self whenReady:^(CefRefPtr<CefBrowser> b) { b->Reload(); }];
}

- (void)stopLoading {
  [self whenReady:^(CefRefPtr<CefBrowser> b) { b->StopLoad(); }];
}

- (void)close {
  _closeRequested = YES;
  switch (_state) {
    case BRTabStateNotCreated:
      [self finishClose];
      break;
    case BRTabStateCreated:
    case BRTabStateClosing:
      // Closing again is how a close cancelled via beforeunload is retried.
      _state = BRTabStateClosing;
      if (_unloadDialogPending) {
        _closeAfterDialog = YES;  // issued when the dialog ends with "Leave"
      } else if (_browser) {
        _browser->GetHost()->CloseBrowser(false);
      }
      break;
    default:  // Creating: closed in br_afterCreated. Closed: nothing to do.
      break;
  }
}

- (void)focus {
  [self whenReady:^(CefRefPtr<CefBrowser> b) { b->GetHost()->SetFocus(true); }];
}

// Our own beforeunload prompt (the page's message is not exposed by the default text anyway).
- (void)br_unloadDialogWithCallback:(CefRefPtr<CefJSDialogCallback>)callback {
  _unloadDialogPending = YES;
  NSAlert *alert = [[NSAlert alloc] init];
  alert.messageText = @"Leave site?";
  alert.informativeText = @"Changes you made may not be saved.";
  [alert addButtonWithTitle:@"Leave"];
  [alert addButtonWithTitle:@"Stay"];
  __weak BRTab *weakSelf = self;
  void (^done)(NSModalResponse) = ^(NSModalResponse r) {
    BOOL leave = (r == NSAlertFirstButtonReturn);
    callback->Continue(leave, CefString());
    BRTab *s = weakSelf;
    if (!s) return;
    s->_unloadDialogPending = NO;
    BOOL closeAfter = s->_closeAfterDialog;
    s->_closeAfterDialog = NO;
    if (!leave) {
      [s br_closeCancelled];
    } else if (closeAfter && s->_state == BRTabStateClosing && s->_browser) {
      // Cmd-Q arrived while a navigation's dialog was up: carry out that close now.
      s->_browser->GetHost()->CloseBrowser(false);
    }
  };
  NSWindow *w = _hostView.window;
  dispatch_async(dispatch_get_main_queue(), ^{
    if (w) {
      [alert beginSheetModalForWindow:w completionHandler:done];
    } else {
      done([alert runModal]);
    }
  });
}

// The user chose "Stay": the tab (and the app, if quitting) carries on.
- (void)br_closeCancelled {
  if (_state == BRTabStateClosing) _state = BRTabStateCreated;
  _closeRequested = NO;
  [BREngine quitCancelled];
}

- (void)br_closeForQuit {
  [self close];
}

#pragma mark - CEF event handling (main thread == CEF UI thread)

- (void)br_popupToURL:(NSString *)url {
  NSURL *u = [NSURL URLWithString:url];
  if (u) [self navigateTo:u];
}

- (void)br_titleChanged:(NSString *)title {
  self.title = title;
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tab:didChangeTitle:)]) [d tab:self didChangeTitle:title];
}

- (void)br_addressChanged:(NSString *)urlString {
  NSURL *u = [NSURL URLWithString:urlString];
  if (!u) return;
  self.url = u;
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tab:didChangeURL:)]) [d tab:self didChangeURL:u];
}

- (void)br_progressChanged:(double)progress {
  self.loadProgress = progress;
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tab:didChangeLoadProgress:)]) {
    [d tab:self didChangeLoadProgress:progress];
  }
}

- (void)br_loadingState:(BOOL)loading back:(BOOL)back forward:(BOOL)forward {
  self.isLoading = loading;
  self.canGoBack = back;
  self.canGoForward = forward;
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tab:didChangeLoadingState:)]) {
    [d tab:self didChangeLoadingState:loading];
  }
}

@end
