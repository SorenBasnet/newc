#import "BRTab.h"
#import "BRInternal.h"

#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_context_menu_handler.h"
#import "BRClientHandlers.h"
#include "include/cef_find_handler.h"
#include "include/cef_image.h"
#include "include/cef_devtools_message_observer.h"
#include "include/cef_keyboard_handler.h"
#include "include/cef_string_visitor.h"
#include "include/cef_request_handler.h"
#include "include/cef_jsdialog_handler.h"
#include <cmath>
#include <functional>
#include <vector>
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

@interface BRPageText ()
- (instancetype)initWithText:(NSString *)text title:(NSString *)title truncated:(BOOL)truncated
            hasSensitiveForm:(BOOL)sensitive checkFailed:(BOOL)checkFailed;
@end

@implementation BRPageText
- (instancetype)initWithText:(NSString *)text title:(NSString *)title truncated:(BOOL)truncated
            hasSensitiveForm:(BOOL)sensitive checkFailed:(BOOL)checkFailed {
  if ((self = [super init])) {
    // A sensitive or unchecked page never carries text, whatever the caller passed.
    BOOL blocked = sensitive || checkFailed;
    _text = blocked ? @"" : [text copy];
    _title = [title copy];
    _truncated = blocked ? NO : truncated;
    _hasSensitiveForm = sensitive;
    _checkFailed = checkFailed;
  }
  return self;
}
@end

@interface BRTab ()
@property (nonatomic, readwrite, copy) NSString *title;
@property (nonatomic, readwrite, copy, nullable) NSURL *url;
@property (nonatomic, readwrite) double loadProgress;
@property (nonatomic, readwrite) BOOL isLoading;
@property (nonatomic, readwrite) BOOL canGoBack;
@property (nonatomic, readwrite) BOOL canGoForward;
@property (nonatomic, readwrite, nullable) NSImage *favicon;
@property (nonatomic, readwrite) double zoomPercent;
- (void)br_hostViewDidMoveToWindow;
- (void)br_afterCreated:(CefRefPtr<CefBrowser>)browser;
- (void)br_beforeClose;
- (void)br_titleChanged:(NSString *)title;
- (void)br_addressChanged:(NSString *)url;
- (void)br_mainFrameLoadStarted:(NSString *)url;
- (void)br_faviconURLs:(const std::vector<CefString> &)urls browser:(CefRefPtr<CefBrowser>)browser;
- (void)br_faviconDownloaded:(CefRefPtr<CefImage>)image generation:(NSUInteger)generation;
- (void)br_progressChanged:(double)progress;
- (void)br_loadingState:(BOOL)loading back:(BOOL)back forward:(BOOL)forward;
- (void)br_popupToURL:(NSString *)url inBackground:(BOOL)background currentTab:(BOOL)currentTab;
- (void)br_findResultCount:(int)count active:(int)active final:(BOOL)final;
- (void)refreshZoom;
- (void)br_unloadDialogWithCallback:(CefRefPtr<CefJSDialogCallback>)callback;
- (void)br_closeCancelled:(BOOL)wasClosing;
- (void)br_renderProcessTerminated:(BRTerminationStatus)status;
- (void)br_closeBrowserNow;
- (NSString *)br_devToolsTitle;
- (void)br_setDevToolsWindow:(NSWindow *)window;
- (void)br_cancelPageTextJobs;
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

// Delivers a favicon download result back to the tab. Holds the tab weakly; the generation
// captured at request time lets the tab drop results for an outdated page.
class BRFaviconCallback : public CefDownloadImageCallback {
 public:
  BRFaviconCallback(BRTab* tab, NSUInteger generation) : tab_(tab), generation_(generation) {}
  void OnDownloadImageFinished(const CefString&, int, CefRefPtr<CefImage> image) override {
    CEF_REQUIRE_UI_THREAD();
    [tab_ br_faviconDownloaded:image generation:generation_];
  }

 private:
  __weak BRTab* tab_;
  NSUInteger generation_;
  IMPLEMENT_REFCOUNTING(BRFaviconCallback);
  DISALLOW_COPY_AND_ASSIGN(BRFaviconCallback);
};

// Minimal client for the DevTools browser. It is deliberately NOT a BRClient: its callbacks must
// never reach the tab's state, the engine registry or the quit sequence. The only thing it does
// is name the window. DoClose is left at its default (false), so CEF closes the DevTools window
// itself. Holds the tab weakly (read-only, for the title).
class BRDevToolsClient : public CefClient, public CefLifeSpanHandler, public CefDisplayHandler {
 public:
  explicit BRDevToolsClient(BRTab* tab) : tab_(tab) {}
  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }

  // DevTools frontend popups never become stray browsers. A user-gesture http(s) link goes to
  // the owning tab's new-tab path.
  bool OnBeforePopup(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>, int, const CefString& target_url,
                     const CefString&, CefLifeSpanHandler::WindowOpenDisposition, bool user_gesture,
                     const CefPopupFeatures&, CefWindowInfo&, CefRefPtr<CefClient>&,
                     CefBrowserSettings&, CefRefPtr<CefDictionaryValue>&, bool*) override {
    CEF_REQUIRE_UI_THREAD();
    NSString* url = [NSString stringWithUTF8String:target_url.ToString().c_str()] ?: @"";
    BRTab* tab = tab_;
    if (tab && user_gesture && ([url hasPrefix:@"http://"] || [url hasPrefix:@"https://"])) {
      __weak BRTab* weakTab = tab;
      dispatch_async(dispatch_get_main_queue(), ^{
        [weakTab br_popupToURL:url inBackground:NO currentTab:NO];
      });
    }
    return true;
  }

  void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
    CEF_REQUIRE_UI_THREAD();
    [BREngine devToolsBrowserOpened];
    if ([BREngine isQuitting] || !tab_) {
      browser->GetHost()->CloseBrowser(true);  // opened too late: close it right away
      return;
    }
    SetTitle(browser);
  }
  void OnBeforeClose(CefRefPtr<CefBrowser>) override {
    CEF_REQUIRE_UI_THREAD();
    [BREngine devToolsBrowserClosed];
  }
  void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString&) override {
    CEF_REQUIRE_UI_THREAD();
    SetTitle(browser);
  }

 private:
  void SetTitle(CefRefPtr<CefBrowser> browser) {
    BRTab* tab = tab_;
    if (!tab) return;
    NSView* view = (__bridge NSView*)browser->GetHost()->GetWindowHandle();
    NSWindow* window = view.window;
    window.title = [tab br_devToolsTitle];
    [tab br_setDevToolsWindow:window];
  }
  __weak BRTab* tab_;
  IMPLEMENT_REFCOUNTING(BRDevToolsClient);
  DISALLOW_COPY_AND_ASSIGN(BRDevToolsClient);
};

// ---- Page text (docs/architecture.md, "Page text") ----
// One job per readablePageTextWithCompletion: call. Stage 0 checks the URL, then asks the DevTools
// protocol for the DOM tree (own session, no page JavaScript) and looks for login / payment /
// editable fields (the JSON is parsed and walked on a background queue); only if none is found does
// stage 1 ask the main frame for its text. Each stage has its own 3 s timeout. Everything except
// the parse runs on the UI (= main) thread. The completion fires exactly once (|done_| guards every path).
class BRPageTextJob : public CefDevToolsMessageObserver, public CefStringVisitor {
 public:
  enum Outcome { kNil, kSensitive, kCheckFailed, kText };
  enum Scan { kScanClean, kScanSensitive, kScanFailed };

  BRPageTextJob(BRTab* tab, void (^completion)(BRPageText*), std::function<void(BRPageTextJob*)> onDone)
      : tab_(tab), completion_([completion copy]), on_done_(std::move(onDone)) {}

  void Start(CefRefPtr<CefBrowser> browser) {
    CEF_REQUIRE_UI_THREAD();
    if (done_) return;
    browser_ = browser;
    CefRefPtr<CefFrame> frame = browser->GetMainFrame();
    if (!frame) { Finish(kNil, nil, NO); return; }
    frame_id_ = frame->GetIdentifier();
    frame_url_ = frame->GetURL();
    NSString* url = [NSString stringWithUTF8String:frame_url_.ToString().c_str()] ?: @"";
    NSString* lower = url.lowercaseString;
    if (![lower hasPrefix:@"http://"] && ![lower hasPrefix:@"https://"]) { Finish(kNil, nil, NO); return; }
    if (SensitivePath(url)) { Finish(kSensitive, nil, NO); return; }
    CefRefPtr<CefBrowserHost> host = browser->GetHost();
    registration_ = host->AddDevToolsMessageObserver(this);
    CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
    params->SetInt("depth", -1);
    params->SetBool("pierce", true);
    doc_id_ = registration_ ? host->ExecuteDevToolsMethod(0, "DOM.getDocument", params) : 0;
    if (doc_id_ == 0) { Finish(kCheckFailed, nil, NO); return; }   // cannot check: fail closed
    StartTimer(0);
  }

  // Tab closed, crashed or closing: no result.
  void Cancel() { cancelled_ = true; Finish(kNil, nil, NO); }

  // CefDevToolsMessageObserver
  void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser, int message_id, bool success,
                              const void* result, size_t size) override {
    CEF_REQUIRE_UI_THREAD();
    if (done_ || message_id != doc_id_ || got_result_) return;
    got_result_ = true;
    // Release the DOM agent's state in our session (its result is ignored).
    browser->GetHost()->ExecuteDevToolsMethod(0, "DOM.disable", nullptr);
    if (!success || !result || size == 0) { Finish(kCheckFailed, nil, NO); return; }
    // Parse and walk off the main thread; the answer comes back on main. The timer (stage 0) and
    // Cancel() still apply meanwhile: |done_| is re-checked when the result arrives.
    NSData* data = [NSData dataWithBytes:result length:size];
    CefRefPtr<BRPageTextJob> self(this);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      Scan r = ScanTree(data);
      dispatch_async(dispatch_get_main_queue(), ^{ self->ScanDone(r); });
    });
  }
  void OnDevToolsAgentDetached(CefRefPtr<CefBrowser>) override { Timeout(stage_); }

  // CefStringVisitor
  void Visit(const CefString& string) override {
    CEF_REQUIRE_UI_THREAD();
    if (done_ || stage_ != 1) return;
    if (!SameFrame()) { Finish(kNil, nil, NO); return; }
    BOOL truncated = NO;
    NSString* text = Normalize([NSString stringWithUTF8String:string.ToString().c_str()] ?: @"", &truncated);
    Finish(kText, text, truncated);
  }

 private:
  void ScanDone(Scan r) {
    if (done_) return;
    if (r == kScanFailed) { Finish(kCheckFailed, nil, NO); return; }
    if (r == kScanSensitive) { Finish(kSensitive, nil, NO); return; }
    if (!SameFrame()) { Finish(kNil, nil, NO); return; }
    CefRefPtr<CefFrame> frame = browser_ ? browser_->GetMainFrame() : nullptr;
    if (!frame) { Finish(kNil, nil, NO); return; }
    stage_ = 1;
    StartTimer(1);   // a fresh 3 s for reading the text
    frame->GetText(this);
  }

  void StartTimer(int stage) {
    CefRefPtr<BRPageTextJob> self(this);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      self->Timeout(stage);
    });
  }

  // Stage 0 failure = fail closed (check failed); stage 1 (reading text) failure = no result.
  void Timeout(int stage) {
    if (done_ || stage != stage_) return;
    if (stage == 0) Finish(kCheckFailed, nil, NO); else Finish(kNil, nil, NO);
  }

  bool SameFrame() {
    CefRefPtr<CefFrame> f = browser_ ? browser_->GetMainFrame() : nullptr;
    return f && f->GetIdentifier() == frame_id_ && f->GetURL() == frame_url_;
  }

  // Login / checkout style paths (case-insensitive), by path segment.
  static bool SensitivePath(NSString* url) {
    NSURL* parsed = [NSURL URLWithString:url];
    NSString* path = [parsed.path lowercaseString] ?: @"";
    if ([path containsString:@"/account/login"]) return true;
    for (NSString* seg in [path componentsSeparatedByString:@"/"]) {
      if ([seg isEqualToString:@"auth"] || [seg isEqualToString:@"oauth"] || [seg isEqualToString:@"sso"]) return true;
      for (NSString* pre in @[@"login", @"signin", @"sign-in", @"checkout", @"payment"]) {
        if ([seg hasPrefix:pre]) return true;
      }
    }
    return false;
  }

  static BOOL ContainsAny(NSString* hay, NSArray<NSString*>* needles) {
    for (NSString* n in needles) if ([hay containsString:n]) return YES;
    return NO;
  }

  // Parses the DOM.getDocument result and walks the whole tree (iteratively: no recursion limit).
  // Runs on a background queue; touches no CEF object.
  static Scan ScanTree(NSData* data) {
    static NSArray<NSString*>* cardWords = @[@"cardnumber", @"card-number", @"card_number", @"cardnum",
                                             @"cc-number", @"cc_number", @"ccnumber", @"cc-num", @"cvv",
                                             @"cvc", @"securitycode", @"security-code"];
    static NSArray<NSString*>* loginNames = @[@"pass", @"pwd", @"otp"];
    static NSArray<NSString*>* actionWords = @[@"login", @"signin", @"sign-in", @"sign_in", @"log-in",
                                               @"auth", @"session", @"checkout"];
    static NSArray<NSString*>* frameWords = @[@"stripe", @"paypal", @"braintree", @"adyen", @"squareup",
                                              @"checkout", @"payment", @"login", @"signin", @"sign-in",
                                              @"accounts.", @"auth", @"oauth", @"sso", @"okta", @"auth0",
                                              @"log-in", @"sign_in", @"pay.google", @"klarna",
                                              @"applepay", @"apple-pay"];
    id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![json isKindOfClass:NSDictionary.class]) return kScanFailed;
    id root = ((NSDictionary*)json)[@"root"];
    if (![root isKindOfClass:NSDictionary.class]) return kScanFailed;
    NSMutableArray<NSDictionary*>* stack = [NSMutableArray arrayWithObject:root];
    NSUInteger visited = 0;
    while (stack.count) @autoreleasepool {   // frees per-node temporaries as it goes
      NSDictionary* node = stack.lastObject;
      [stack removeLastObject];
      if (++visited > 2000000) return kScanFailed;   // absurd tree
      id rawName = node[@"nodeName"];
      NSString* name = [rawName isKindOfClass:NSString.class] ? [(NSString*)rawName lowercaseString] : @"";
      BOOL isInput = [name isEqualToString:@"input"];
      BOOL isForm = [name isEqualToString:@"form"];
      BOOL isFrame = [name isEqualToString:@"iframe"] || [name isEqualToString:@"frame"] ||
                     [name isEqualToString:@"object"] || [name isEqualToString:@"embed"];
      NSArray* attrs = [node[@"attributes"] isKindOfClass:NSArray.class] ? node[@"attributes"] : nil;
      for (NSUInteger i = 0; attrs && i + 1 < attrs.count; i += 2) {
        if (![attrs[i] isKindOfClass:NSString.class] || ![attrs[i + 1] isKindOfClass:NSString.class]) continue;
        NSString* key = [attrs[i] lowercaseString];
        NSString* val = [attrs[i + 1] lowercaseString];
        // Text the user may be typing (drafts) would be part of the page text.
        if ([key isEqualToString:@"contenteditable"] && ![val isEqualToString:@"false"]) return kScanSensitive;
        if (isInput) {
          if ([key isEqualToString:@"type"] && [val containsString:@"password"]) return kScanSensitive;
          if ([key isEqualToString:@"autocomplete"]) {
            for (NSString* tok in [val componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
              if ([tok hasPrefix:@"cc-"] || [tok isEqualToString:@"current-password"] ||
                  [tok isEqualToString:@"new-password"] || [tok isEqualToString:@"one-time-code"] ||
                  [tok isEqualToString:@"username"] || [tok isEqualToString:@"webauthn"]) return kScanSensitive;
            }
          }
          if (([key isEqualToString:@"name"] || [key isEqualToString:@"id"]) &&
              (ContainsAny(val, cardWords) || ContainsAny(val, loginNames))) return kScanSensitive;
        } else if (isForm) {
          if ([key isEqualToString:@"action"] && ContainsAny(val, actionWords)) return kScanSensitive;
        } else if (isFrame) {
          if (([key isEqualToString:@"src"] || [key isEqualToString:@"name"] || [key isEqualToString:@"id"] ||
               [key isEqualToString:@"title"] || [key isEqualToString:@"data"]) && ContainsAny(val, frameWords))
            return kScanSensitive;
        }
      }
      for (NSString* k in @[@"children", @"shadowRoots", @"pseudoElements"]) {
        id list = node[k];
        if (![list isKindOfClass:NSArray.class]) continue;
        for (id c in (NSArray*)list) if ([c isKindOfClass:NSDictionary.class]) [stack addObject:c];
      }
      for (NSString* k in @[@"contentDocument", @"templateContent", @"importedDocument"]) {
        id c = node[k];
        if ([c isKindOfClass:NSDictionary.class]) [stack addObject:c];
      }
    }
    return kScanClean;
  }

  // Spaces/tabs -> one space, lines trimmed, blank-line runs -> one blank line; cap 20,000 units.
  static NSString* Normalize(NSString* raw, BOOL* truncated) {
    NSMutableArray<NSString*>* lines = [NSMutableArray array];
    BOOL lastBlank = YES;
    NSCharacterSet* ws = NSCharacterSet.whitespaceCharacterSet;
    NSString* flat = [[raw stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
        stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    for (NSString* line in [flat componentsSeparatedByString:@"\n"]) {
      NSString* t = [[[line componentsSeparatedByCharactersInSet:ws]
          filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" "];
      if (t.length == 0) {
        if (!lastBlank) [lines addObject:@""];
        lastBlank = YES;
      } else {
        [lines addObject:t];
        lastBlank = NO;
      }
    }
    NSString* text = [[lines componentsJoinedByString:@"\n"]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    const NSUInteger cap = 20000;
    *truncated = NO;
    if (text.length > cap) {
      NSRange r = [text rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, cap)];
      if (NSMaxRange(r) > cap) r.length = cap - r.location;   // a cluster straddling the cap is dropped
      text = [[text substringToIndex:NSMaxRange(r)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
      *truncated = YES;
    }
    return text;
  }

  void Finish(Outcome outcome, NSString* text, BOOL truncated) {
    if (done_) return;
    done_ = true;
    CefRefPtr<BRPageTextJob> keep(this);
    // Drop everything that could keep CEF objects alive through a pending timer or block.
    registration_ = nullptr;   // removes the observer
    // getDocument sent but its answer never came (timeout): switch the DOM agent off again, or the
    // renderer keeps tracking this page's DOM until navigation. Commands run in order, so this
    // follows the pending getDocument. Not needed when the tab is closing or crashed.
    if (browser_ && doc_id_ != 0 && !got_result_ && !cancelled_) {
      browser_->GetHost()->ExecuteDevToolsMethod(0, "DOM.disable", nullptr);
    }
    browser_ = nullptr;
    frame_id_ = CefString();
    frame_url_ = CefString();
    BRTab* tab = tab_;
    if (on_done_) on_done_(this);
    on_done_ = nullptr;
    BRPageText* result = nil;
    if (outcome != kNil && (outcome != kText || tab)) {
      result = [[BRPageText alloc] initWithText:(outcome == kText ? text : @"")
                                          title:tab.title ?: @""
                                      truncated:truncated
                               hasSensitiveForm:outcome == kSensitive
                                    checkFailed:outcome == kCheckFailed];
    }
    void (^completion)(BRPageText*) = completion_;
    completion_ = nil;
    if ([NSThread isMainThread]) {
      completion(result);
    } else {
      dispatch_async(dispatch_get_main_queue(), ^{ completion(result); });
    }
  }

  __weak BRTab* tab_;
  void (^completion_)(BRPageText*);
  std::function<void(BRPageTextJob*)> on_done_;
  CefRefPtr<CefBrowser> browser_;
  CefRefPtr<CefRegistration> registration_;
  CefString frame_id_, frame_url_;
  int doc_id_ = 0;
  int stage_ = 0;   // 0 = checking forms, 1 = reading text
  bool got_result_ = false;
  bool cancelled_ = false;
  bool done_ = false;
  IMPLEMENT_REFCOUNTING(BRPageTextJob);
  DISALLOW_COPY_AND_ASSIGN(BRPageTextJob);
};

// Client holds the tab weakly. The engine registry keeps the tab alive until OnBeforeClose.
class BRClient : public CefClient,
                 public CefLifeSpanHandler,
                 public CefDisplayHandler,
                 public CefLoadHandler,
                 public CefJSDialogHandler,
                 public CefKeyboardHandler,
                 public CefFindHandler,
                 public CefRequestHandler,
                 public CefContextMenuHandler {
 public:
  explicit BRClient(BRTab* tab)
      : tab_(tab), download_(BRMakeDownloadHandler(tab)), permission_(BRMakePermissionHandler(tab)) {}

  CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return download_; }
  CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return permission_; }

  CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
  CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
  CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
  CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
  CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
  CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
  CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }
  CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }

  // CefContextMenuHandler: adds "AI Meaning" under Copy for a short, non-editable selection.
  // The text is re-derived from |params| in OnContextMenuCommand (CEF guarantees the same values),
  // so no per-tab state is kept and nothing can go stale or be missed if dismissal is ordered
  // before the command.
  void OnBeforeContextMenu(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                           CefRefPtr<CefContextMenuParams> params,
                           CefRefPtr<CefMenuModel> model) override {
    CEF_REQUIRE_UI_THREAD();
    if (![BREngine offersAIMeaning]) return;
    // Translate goes in first so Meaning / Explain (inserted next, also right after Copy) sit above it.
    // With Copy present each item is inserted right after it, so Translate goes in first; without
    // Copy items are appended, so Translate must go in last. Either way it ends up below Meaning/Explain.
    bool hasCopy = model->GetIndexOf(MENU_ID_COPY) >= 0;
    if (hasCopy && AITranslateText(params) != nil) AddAIItem(model, MENU_ID_USER_FIRST + 3, "AI Translate");
    // Meaning (1-5 words) and Explain (6+ words) never both qualify for the same selection.
    if (AIMeaningText(params) != nil) {
      AddAIItem(model, MENU_ID_USER_FIRST, "AI Meaning");
    } else if (AIExplainText(params) != nil) {
      AddAIItem(model, MENU_ID_USER_FIRST + 1, "AI Explain");
    }
    if (!hasCopy && AITranslateText(params) != nil) AddAIItem(model, MENU_ID_USER_FIRST + 3, "AI Translate");
    // Summarize: anywhere on an http(s) page outside editable fields, after a separator at the end.
    if (AISummaryOffered(params)) {
      if (model->GetCount() > 0) model->AddSeparator();
      model->AddItem(MENU_ID_USER_FIRST + 2, "AI Summarize Page");
    }
  }

  bool OnContextMenuCommand(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame>,
                            CefRefPtr<CefContextMenuParams> params, int command_id,
                            EventFlags) override {
    CEF_REQUIRE_UI_THREAD();
    if (command_id == MENU_ID_USER_FIRST) {
      DispatchAIRequest(browser, params, AIMeaningText(params),
                        @selector(tab:requestsAIMeaningOfText:atPoint:),
                        ^(id<BRTabDelegate> d, BRTab* t, NSString* text, NSPoint p) {
                          [d tab:t requestsAIMeaningOfText:text atPoint:p];
                        });
      return true;
    }
    if (command_id == MENU_ID_USER_FIRST + 1) {
      DispatchAIRequest(browser, params, AIExplainText(params),
                        @selector(tab:requestsAIExplanationOfText:atPoint:),
                        ^(id<BRTabDelegate> d, BRTab* t, NSString* text, NSPoint p) {
                          [d tab:t requestsAIExplanationOfText:text atPoint:p];
                        });
      return true;
    }
    if (command_id == MENU_ID_USER_FIRST + 3) {
      DispatchAIRequest(browser, params, AITranslateText(params),
                        @selector(tab:requestsAITranslationOfText:atPoint:),
                        ^(id<BRTabDelegate> d, BRTab* t, NSString* text, NSPoint p) {
                          [d tab:t requestsAITranslationOfText:text atPoint:p];
                        });
      return true;
    }
    if (command_id == MENU_ID_USER_FIRST + 2) {
      if (!AISummaryOffered(params)) return true;
      DispatchAIRequest(browser, params, @"", @selector(tab:requestsAISummaryAtPoint:),
                        ^(id<BRTabDelegate> d, BRTab* t, NSString*, NSPoint p) {
                          [d tab:t requestsAISummaryAtPoint:p];
                        });
      return true;
    }
    return false;
  }

  // CefRequestHandler: renderer crashed or was killed.
  void OnRenderProcessTerminated(CefRefPtr<CefBrowser>, TerminationStatus status, int,
                                 const CefString&) override {
    CEF_REQUIRE_UI_THREAD();
    BRTerminationStatus s;
    switch (status) {
      case TS_ABNORMAL_TERMINATION: s = BRTerminationStatusAbnormal; break;
      case TS_PROCESS_WAS_KILLED: s = BRTerminationStatusKilled; break;
      case TS_PROCESS_CRASHED: s = BRTerminationStatusCrashed; break;
      case TS_PROCESS_OOM: s = BRTerminationStatusOutOfMemory; break;
      default: s = BRTerminationStatusOther; break;
    }
    [tab_ br_renderProcessTerminated:s];
  }

  void OnFindResult(CefRefPtr<CefBrowser>, int, int count, const CefRect&, int activeMatchOrdinal,
                    bool finalUpdate) override {
    CEF_REQUIRE_UI_THREAD();
    [tab_ br_findResultCount:count active:activeMatchOrdinal final:finalUpdate];
  }

  // Lets the UI claim key equivalents (Cmd-T, Cmd-W, ...) before the page sees them. Only
  // command/control chords are offered. When the delegate claims one we return true: CEF then
  // neither delivers it to the page nor re-dispatches it to the menu, so it runs exactly once.
  // |is_keyboard_shortcut| is deliberately left false: it would make CEF re-dispatch unclaimed
  // events to the menu after the page ignores them, which would double-fire shortcuts the
  // delegate already handled itself.
  bool OnPreKeyEvent(CefRefPtr<CefBrowser>, const CefKeyEvent& event, CefEventHandle os_event,
                     bool*) override {
    CEF_REQUIRE_UI_THREAD();
    if (event.type != KEYEVENT_RAWKEYDOWN && event.type != KEYEVENT_KEYDOWN) return false;
    if (!(event.modifiers & (EVENTFLAG_COMMAND_DOWN | EVENTFLAG_CONTROL_DOWN))) return false;
    NSEvent* nsEvent = (__bridge NSEvent*)os_event;
    // Modifier-only presses arrive as NSEventTypeFlagsChanged; only real key-downs are shortcuts
    // (calling -characters on a non-key event raises an exception).
    if (nsEvent.type != NSEventTypeKeyDown) return false;
    BRTab* tab = tab_;
    if (!nsEvent || !tab) return false;
    id<BRTabDelegate> d = tab.delegate;
    if (![d respondsToSelector:@selector(tab:shouldHandleKeyEquivalent:)]) return false;
    return [d tab:tab shouldHandleKeyEquivalent:nsEvent];
  }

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
                     CefLifeSpanHandler::WindowOpenDisposition disposition, bool user_gesture,
                     const CefPopupFeatures&, CefWindowInfo&,
                     CefRefPtr<CefClient>&, CefBrowserSettings&,
                     CefRefPtr<CefDictionaryValue>&, bool*) override {
    CEF_REQUIRE_UI_THREAD();
    NSString* url = Str(target_url);
    BRTab* tab = tab_;
    if (tab && user_gesture && url.length && ![url isEqualToString:@"about:blank"]) {
      __weak BRTab* weakTab = tab;
      dispatch_async(dispatch_get_main_queue(), ^{
        [weakTab br_popupToURL:url inBackground:disposition == CEF_WOD_NEW_BACKGROUND_TAB
                                                  currentTab:disposition == CEF_WOD_CURRENT_TAB];
      });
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
    // The close is proceeding (beforeunload allowed it): DevTools goes with the page.
    browser->GetHost()->CloseDevTools();
    // Deferred so CEF's call stack unwinds before the view goes away.
    dispatch_async(dispatch_get_main_queue(), ^{ [child removeFromSuperview]; });
    return true;
  }

  void OnBeforeClose(CefRefPtr<CefBrowser>) override {
    CEF_REQUIRE_UI_THREAD();
    permission_->CancelAll();  // before tabDidClose: so the UI can drop prompts
    download_->TabClosed();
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

  void OnFaviconURLChange(CefRefPtr<CefBrowser> browser,
                          const std::vector<CefString>& icon_urls) override {
    CEF_REQUIRE_UI_THREAD();
    [tab_ br_faviconURLs:icon_urls browser:browser];
  }

  void OnLoadingProgressChange(CefRefPtr<CefBrowser>, double progress) override {
    [tab_ br_progressChanged:progress];
  }

  // CefLoadHandler
  void OnLoadStart(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame> frame, TransitionType) override {
    if (frame->IsMain()) [tab_ br_mainFrameLoadStarted:Str(frame->GetURL())];
  }

  void OnLoadingStateChange(CefRefPtr<CefBrowser>, bool isLoading, bool canGoBack,
                            bool canGoForward) override {
    [tab_ br_loadingState:isLoading back:canGoBack forward:canGoForward];
  }

 private:
  static void AddAIItem(CefRefPtr<CefMenuModel> model, int id, const char* title) {
    int copy = model->GetIndexOf(MENU_ID_COPY);
    if (copy >= 0) {
      model->InsertItemAt(static_cast<size_t>(copy) + 1, id, title);
    } else {
      model->AddItem(id, title);
    }
  }

  // Calls |sel| (tab:requests...OfText:atPoint:) on the delegate once the menu has closed.
  void DispatchAIRequest(CefRefPtr<CefBrowser> browser, CefRefPtr<CefContextMenuParams> params,
                         NSString* text, SEL sel,
                         void (^deliver)(id<BRTabDelegate>, BRTab*, NSString*, NSPoint)) {
    BRTab* tab = tab_;
    if (!tab || !text) return;
    if (![tab.delegate respondsToSelector:sel]) return;
    // CEF x/y are DIPs from the browser view's top-left; convert to tab.view (AppKit).
    NSPoint point = NSZeroPoint;
    NSView* child = (__bridge NSView*)browser->GetHost()->GetWindowHandle();
    NSView* host = tab.view;
    if (child && host) {
      CGFloat y = child.isFlipped ? params->GetYCoord() : child.bounds.size.height - params->GetYCoord();
      point = [host convertPoint:NSMakePoint(params->GetXCoord(), y) fromView:child];
    }
    // Deferred so the NSMenu tracking loop unwinds before a transient popover opens.
    __weak BRTab* weakTab = tab;
    dispatch_async(dispatch_get_main_queue(), ^{
      BRTab* t = weakTab;
      id<BRTabDelegate> del = t.delegate;
      if (t && [del respondsToSelector:sel]) deliver(del, t, text, point);
    });
  }

  // AI Summarize Page: not in an editable field, and the page is http(s) (never about:, file:,
  // chrome:, devtools:).
  static bool AISummaryOffered(CefRefPtr<CefContextMenuParams> params) {
    if ((params->GetTypeFlags() & CM_TYPEFLAG_EDITABLE) || params->IsEditable()) return false;
    NSString* url = [Str(params->GetPageUrl()) lowercaseString];
    return [url hasPrefix:@"http://"] || [url hasPrefix:@"https://"];
  }

  // Trimmed selection when it qualifies for AI Explain (6+ words, <= 1000 chars), else nil.
  static NSString* AIExplainText(CefRefPtr<CefContextMenuParams> params) {
    return AIPassageText(params, 6);
  }

  // Trimmed selection when it qualifies for AI Translate (1+ words, <= 1000 chars, same privacy rules).
  static NSString* AITranslateText(CefRefPtr<CefContextMenuParams> params) {
    return AIPassageText(params, 1);
  }

  // Shared by Explain and Translate: non-editable selection of |minWords|+ words, <= 1000 UTF-16
  // units, no "@", no 7+ digit run (spaces, dashes, dots, parentheses ignored).
  static NSString* AIPassageText(CefRefPtr<CefContextMenuParams> params, NSUInteger minWords) {
    if (!(params->GetTypeFlags() & CM_TYPEFLAG_SELECTION)) return nil;
    if ((params->GetTypeFlags() & CM_TYPEFLAG_EDITABLE) || params->IsEditable()) return nil;
    NSString* text = [Str(params->GetSelectionText())
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length < 1 || text.length > 1000) return nil;
    if ([text rangeOfString:@"@"].location != NSNotFound) return nil;   // emails
    // 7+ digits in a row, ignoring spaces, dashes, dots and parentheses (card/phone/account numbers).
    NSCharacterSet* decimals = NSCharacterSet.decimalDigitCharacterSet;
    NSUInteger run = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
      unichar c = [text characterAtIndex:i];
      if ([decimals characterIsMember:c]) {
        if (++run >= 7) return nil;
      } else if (!(c == ' ' || c == '-' || c == '.' || c == '(' || c == ')')) {
        run = 0;
      }
    }
    // Only digits and separators (one-time codes, PINs, dates): refused.
    NSMutableCharacterSet* nonNumber = [NSMutableCharacterSet whitespaceAndNewlineCharacterSet];
    [nonNumber formUnionWithCharacterSet:decimals];
    [nonNumber addCharactersInString:@"-.()/+"];
    if ([text rangeOfCharacterFromSet:nonNumber.invertedSet].location == NSNotFound &&
        [text rangeOfCharacterFromSet:decimals].location != NSNotFound) return nil;
    NSUInteger words = 0;
    for (NSString* w in [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
      if (w.length) words++;
    }
    return words >= minWords ? text : nil;
  }

  // Trimmed selection when it qualifies for AI Meaning, else nil.
  static NSString* AIMeaningText(CefRefPtr<CefContextMenuParams> params) {
    if (!(params->GetTypeFlags() & CM_TYPEFLAG_SELECTION)) return nil;
    if ((params->GetTypeFlags() & CM_TYPEFLAG_EDITABLE) || params->IsEditable()) return nil;
    NSString* text = [Str(params->GetSelectionText())
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (text.length < 1 || text.length > 60) return nil;
    NSCharacterSet* breaks = NSCharacterSet.newlineCharacterSet;
    if ([text rangeOfCharacterFromSet:breaks].location != NSNotFound) return nil;
    // Likely form data (emails, card numbers): no item.
    if ([text rangeOfString:@"@"].location != NSNotFound) return nil;
    NSUInteger digits = 0;
    NSCharacterSet* decimals = NSCharacterSet.decimalDigitCharacterSet;
    for (NSUInteger i = 0; i < text.length; i++) {
      if ([decimals characterIsMember:[text characterAtIndex:i]] && ++digits >= 4) return nil;
    }
    NSUInteger words = 0;
    for (NSString* w in [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]) {
      if (w.length) words++;
    }
    return (words >= 1 && words <= 5) ? text : nil;
  }

  static NSString* Str(const CefString& s) {
    return [NSString stringWithUTF8String:s.ToString().c_str()] ?: @"";
  }

  __weak BRTab* tab_;
  CefRefPtr<BRDownloadHandlerBase> download_;
  CefRefPtr<BRPermissionHandlerBase> permission_;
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
  NSUInteger _faviconGeneration;
  NSMutableDictionary<NSString *, NSImage *> *_faviconCache;  // page URL (no fragment) -> icon
  __weak NSWindow *_devToolsWindow;  // for title updates only
  BOOL _closeAfterDialog;  // close requested while a (navigation) beforeunload dialog was up
  NSURL *_initialURL;
  NSMutableArray<void (^)(void)> *_queued;
  std::vector<CefRefPtr<BRPageTextJob>> _pageTextJobs;  // in flight; cancelled on close/crash
}

- (NSView *)view { return _hostView; }

- (instancetype)initWithURL:(NSURL *)url delegate:(id<BRTabDelegate>)delegate {
  if ((self = [super init])) {
    _delegate = delegate;
    _initialURL = url;
    _title = @"";
    _zoomPercent = 100;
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
    [self br_cancelPageTextJobs];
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
    [self br_closeBrowserNow];
    [_queued removeAllObjects];
    [self br_cancelPageTextJobs];
    return;
  }
  _state = BRTabStateCreated;
  NSArray *queued = [_queued copy];
  [_queued removeAllObjects];
  for (void (^action)(void) in queued) action();
}

- (void)br_beforeClose {
  [self br_cancelPageTextJobs];
  _browser = nullptr;
  [self finishClose];
}

// Final teardown: notify the delegate and drop the registry's reference.
- (void)finishClose {
  if (_state == BRTabStateClosed) return;
  _state = BRTabStateClosed;
  [_queued removeAllObjects];
  [self br_cancelPageTextJobs];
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
  [self br_cancelPageTextJobs];  // queued or running reads belong to the old page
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
  [self br_cancelPageTextJobs];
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
        [self br_closeBrowserNow];
      }
      break;
    default:  // Creating: closed in br_afterCreated. Closed: nothing to do.
      break;
  }
}

#pragma mark - Page text

- (void)br_cancelPageTextJobs {
  auto jobs = _pageTextJobs;   // Cancel() removes entries from the live vector
  for (auto& j : jobs) j->Cancel();
}

- (void)readablePageTextWithCompletion:(void (^)(BRPageText *_Nullable))completion {
  // Always answered asynchronously, once, on the main thread.
  __block BOOL called = NO;
  void (^reply)(BRPageText *) = ^(BRPageText *r) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (called) return;
      called = YES;
      completion(r);
    });
  };
  if (_closeRequested || _state == BRTabStateClosed) { reply(nil); return; }
  __weak BRTab *weakSelf = self;
  CefRefPtr<BRPageTextJob> job(new BRPageTextJob(self, reply, [weakSelf](BRPageTextJob *j) {
    BRTab *s = weakSelf;
    if (!s) return;
    auto &v = s->_pageTextJobs;
    for (auto it = v.begin(); it != v.end(); ++it) {
      if (it->get() == j) { v.erase(it); break; }
    }
  }));
  _pageTextJobs.push_back(job);
  [self whenReady:^(CefRefPtr<CefBrowser> b) { job->Start(b); }];
  // whenReady drops the action when the tab is already going away: make sure we still answer.
  if (_closeRequested) [self br_cancelPageTextJobs];
}

// DevTools is closed in BRClient::DoClose, once the close is really proceeding (not on "Stay").
- (void)br_closeBrowserNow {
  if (!_browser) return;
  _browser->GetHost()->CloseBrowser(false);
}

#pragma mark - DevTools

- (BOOL)hasDevTools {
  return _browser && _browser->GetHost()->HasDevTools();
}

- (NSString *)br_devToolsTitle {
  NSString *name = self.title.length ? self.title : (self.url.absoluteString ?: @"");
  return [@"DevTools: " stringByAppendingString:name];
}

- (void)showDevTools {
  if (_closeRequested) return;
  [self whenReady:^(CefRefPtr<CefBrowser> b) {
    // Already open: CEF just focuses it and ignores the arguments.
    CefWindowInfo info;  // no parent: CEF creates its own top-level window
    info.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
    b->GetHost()->ShowDevTools(info, new BRDevToolsClient(self), CefBrowserSettings(), CefPoint());
  }];
}

- (void)closeDevTools {
  [self whenReady:^(CefRefPtr<CefBrowser> b) { b->GetHost()->CloseDevTools(); }];
}

- (void)br_setDevToolsWindow:(NSWindow *)window { _devToolsWindow = window; }

- (void)br_renderProcessTerminated:(BRTerminationStatus)status {
  [self br_cancelPageTextJobs];
  if (_state == BRTabStateClosed) return;
  id<BRTabDelegate> d = _delegate;
  BOOL wasLoading = self.isLoading;
  self.isLoading = NO;  // already NO when the delegate hears about the termination
  if ([d respondsToSelector:@selector(tab:renderProcessTerminated:)]) {
    [d tab:self renderProcessTerminated:status];
  }
  if (wasLoading) {
    if ([d respondsToSelector:@selector(tab:didChangeLoadingState:)]) {
      [d tab:self didChangeLoadingState:NO];
    }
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
      // A close was pending if close was requested, state is Closing, or it was deferred.
      [s br_closeCancelled:(closeAfter || s->_closeRequested || s->_state == BRTabStateClosing)];
    } else if (closeAfter && s->_state == BRTabStateClosing && s->_browser) {
      // Cmd-Q arrived while a navigation's dialog was up: carry out that close now.
      [s br_closeBrowserNow];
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
- (void)br_closeCancelled:(BOOL)wasClosing {
  if (_state == BRTabStateClosing) _state = BRTabStateCreated;
  _closeRequested = NO;
  [BREngine quitCancelled];
  if (!wasClosing) return;  // plain navigation beforeunload "Stay": nothing was closing
  // After the reset above, so the delegate sees a usable tab.
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tabDidCancelClose:)]) [d tabDidCancelClose:self];
}

- (void)br_closeForQuit {
  [self close];
}

#pragma mark - CEF event handling (main thread == CEF UI thread)

// Popup policy: the CEF popup is always cancelled. Current-tab dispositions (or a delegate that
// cannot open tabs) load in this tab; everything else asks the UI for a new tab.
- (void)br_popupToURL:(NSString *)url inBackground:(BOOL)background currentTab:(BOOL)currentTab {
  if (_state == BRTabStateClosed || _closeRequested) return;
  NSURL *u = [NSURL URLWithString:url];
  if (!u) return;
  id<BRTabDelegate> d = _delegate;
  if (!currentTab && [d respondsToSelector:@selector(tab:requestsNewTabWithURL:inBackground:)]) {
    [d tab:self requestsNewTabWithURL:u inBackground:background];
  } else {
    [self navigateTo:u];
  }
}

#pragma mark - Find

- (void)findText:(NSString *)text forward:(BOOL)forward matchCase:(BOOL)matchCase findNext:(BOOL)findNext {
  if (text.length == 0) {
    [self stopFinding:YES];
    return;
  }
  NSString *t = [text copy];
  [self whenReady:^(CefRefPtr<CefBrowser> b) {
    b->GetHost()->Find(CefString(t.UTF8String), forward, matchCase, findNext);
  }];
}

- (void)stopFinding:(BOOL)clearSelection {
  [self whenReady:^(CefRefPtr<CefBrowser> b) { b->GetHost()->StopFinding(clearSelection); }];
}

- (void)br_findResultCount:(int)count active:(int)active final:(BOOL)final {
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tab:didUpdateFindResults:activeMatch:finalUpdate:)]) {
    [d tab:self didUpdateFindResults:count activeMatch:active finalUpdate:final];
  }
}

#pragma mark - Zoom

// CEF applies zoom commands asynchronously from the UI thread's point of view, so the percent
// is re-read on the next main-queue turn and again after 150 ms; it is also re-read on every
// OnLoadingStateChange because Chromium zoom is per host and can change on navigation.
- (void)refreshZoom {
  if (!_browser) return;
  double level = _browser->GetHost()->GetZoomLevel();
  double pct = round(100.0 * pow(1.2, level));
  if (pct != self.zoomPercent) self.zoomPercent = pct;
}

// Zoom is per host and applied at commit: before the first main-frame commit (no url yet) a
// command would hit the initial host and be replaced, so it is ignored. After a command, every
// live tab's percent is refreshed because tabs on the same host change together.
- (void)zoomCommand:(cef_zoom_command_t)cmd {
  if (!self.url) return;
  [self whenReady:^(CefRefPtr<CefBrowser> b) {
    if (b->GetHost()->CanZoom(cmd)) b->GetHost()->Zoom(cmd);
  }];
  void (^refreshAll)(void) = ^{
    for (BRTab *t in [BREngine liveTabs]) [t refreshZoom];
  };
  dispatch_async(dispatch_get_main_queue(), refreshAll);
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(),
                 refreshAll);
}

- (void)zoomIn { [self zoomCommand:CEF_ZOOM_COMMAND_IN]; }
- (void)zoomOut { [self zoomCommand:CEF_ZOOM_COMMAND_OUT]; }
- (void)resetZoom { [self zoomCommand:CEF_ZOOM_COMMAND_RESET]; }

- (void)br_titleChanged:(NSString *)title {
  self.title = title;
  _devToolsWindow.title = [self br_devToolsTitle];
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tab:didChangeTitle:)]) [d tab:self didChangeTitle:title];
}

// Cache key: page URL without fragment.
static NSString *FaviconKey(NSString *url) {
  NSRange r = [url rangeOfString:@"#"];
  return r.location == NSNotFound ? url : [url substringToIndex:r.location];
}

- (void)setFaviconAndNotify:(nullable NSImage *)image {
  if (self.favicon == image) return;
  self.favicon = image;
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tab:didChangeFavicon:)]) [d tab:self didChangeFavicon:image];
}

// A new main-frame document started loading: any in-flight download is stale. Chromium does NOT
// re-fire OnFaviconURLChange when going back/forward to a previously visited page (verified), so
// the bridge keeps a small per-tab cache page URL -> icon. If the new URL is cached, switch to
// that icon straight away (no flicker); otherwise clear it. A fresh OnFaviconURLChange (new
// pages, or pages that changed their icon) still downloads and overrides the cached one.
- (void)br_mainFrameLoadStarted:(NSString *)url {
  _faviconGeneration++;
  [self setFaviconAndNotify:_faviconCache[FaviconKey(url)]];
}

- (void)br_faviconURLs:(const std::vector<CefString> &)urls browser:(CefRefPtr<CefBrowser>)browser {
  if (urls.empty()) {
    _faviconGeneration++;
    [self setFaviconAndNotify:nil];
    return;
  }
  // max_image_size is in DIPs: 32 gives crisp 16pt at 2x (and a 1x rep up to 32px).
  // New request supersedes any in-flight one: the newest OnFaviconURLChange wins.
  _faviconGeneration++;
  browser->GetHost()->DownloadImage(urls.front(), true, 32, false,
                                    new BRFaviconCallback(self, _faviconGeneration));
}

- (void)br_faviconDownloaded:(CefRefPtr<CefImage>)image generation:(NSUInteger)generation {
  if (generation != _faviconGeneration || _state == BRTabStateClosed) return;
  if (!image || image->IsEmpty()) return;  // keep whatever we have
  NSImage *result = [[NSImage alloc] init];
  for (float scale : {1.0f, 2.0f}) {
    float actual = 0;
    int w = 0, h = 0;
    if (!image->GetRepresentationInfo(scale, actual, w, h) || actual != scale) continue;
    int pw = 0, ph = 0;
    CefRefPtr<CefBinaryValue> png = image->GetAsPNG(scale, true, pw, ph);
    if (!png || png->GetSize() == 0) continue;
    NSMutableData *data = [NSMutableData dataWithLength:png->GetSize()];
    png->GetData(data.mutableBytes, data.length, 0);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:data];
    if (!rep) continue;
    rep.size = NSMakeSize(pw / scale, ph / scale);  // points
    [result addRepresentation:rep];
  }
  if (result.representations.count == 0) {
    // No exact 1x/2x representation: fall back to whatever CEF has at 1x.
    int pw = 0, ph = 0;
    CefRefPtr<CefBinaryValue> png = image->GetAsPNG(1.0f, true, pw, ph);
    if (!png || png->GetSize() == 0) return;
    NSMutableData *data = [NSMutableData dataWithLength:png->GetSize()];
    png->GetData(data.mutableBytes, data.length, 0);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:data];
    if (!rep) return;
    rep.size = NSMakeSize(pw, ph);
    [result addRepresentation:rep];
  }
  result.size = result.representations.firstObject.size;
  if (self.url) {
    if (!_faviconCache) _faviconCache = [NSMutableDictionary dictionary];
    if (_faviconCache.count >= 64) [_faviconCache removeAllObjects];  // crude bound
    _faviconCache[FaviconKey(self.url.absoluteString)] = result;
  }
  [self setFaviconAndNotify:result];
}

- (void)br_addressChanged:(NSString *)urlString {
  NSURL *u = [NSURL URLWithString:urlString];
  if (!u) return;
  self.url = u;
  if (!self.favicon) {
    NSImage *cached = _faviconCache[FaviconKey(urlString)];
    if (cached) [self setFaviconAndNotify:cached];
  }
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
  [self refreshZoom];
  id<BRTabDelegate> d = _delegate;
  if ([d respondsToSelector:@selector(tab:didChangeLoadingState:)]) {
    [d tab:self didChangeLoadingState:loading];
  }
}

@end
