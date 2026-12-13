// Downloads, permissions and browsing-data calls. Everything runs on the main thread (the CEF UI
// thread on macOS). Contract: docs/architecture.md, "Downloads and permissions".
#import "BRDownloads.h"
#import "BREngine.h"
#import "BRTab.h"
#import "BRClientHandlers.h"

#include <map>
#include <memory>
#include <vector>
#include <set>
#include <string>

#include "include/cef_cookie.h"
#include "include/cef_request_context.h"
#include "include/wrapper/cef_helpers.h"

// MARK: - BRDownloadInfo

@interface BRDownloadInfo ()
- (instancetype)initWithId:(uint32_t)downloadId
                       url:(NSURL *)url
             suggestedName:(NSString *)name
                  fullPath:(nullable NSString *)path
             receivedBytes:(int64_t)received
                totalBytes:(int64_t)total
            bytesPerSecond:(int64_t)speed
                   percent:(NSInteger)percent
                     state:(BRDownloadState)state
                       tab:(nullable BRTab *)tab;
@end

@implementation BRDownloadInfo
- (instancetype)initWithId:(uint32_t)downloadId
                       url:(NSURL *)url
             suggestedName:(NSString *)name
                  fullPath:(NSString *)path
             receivedBytes:(int64_t)received
                totalBytes:(int64_t)total
            bytesPerSecond:(int64_t)speed
                   percent:(NSInteger)percent
                     state:(BRDownloadState)state
                       tab:(BRTab *)tab {
  if ((self = [super init])) {
    _downloadId = downloadId;
    _url = url;
    _suggestedName = [name copy];
    _fullPath = [path copy];
    _receivedBytes = received;
    _totalBytes = total;
    _bytesPerSecond = speed;
    _percent = percent;
    _state = state;
    _tab = tab;
  }
  return self;
}
@end

namespace {

NSString* Str(const CefString& s) {
  return [NSString stringWithUTF8String:s.ToString().c_str()] ?: @"";
}

__weak id<BRDownloadDelegate> g_download_delegate = nil;

struct DownloadEntry {
  BRDownloadInfo* info = nil;                    // latest snapshot
  CefRefPtr<CefDownloadItemCallback> item_cb;    // for cancel/pause/resume
  bool decided = false;                          // the start decision was made
  bool cancel_when_possible = false;             // cancelled before an item callback existed
  std::string reserved_path;                     // path reserved against uniquify collisions
};
std::map<uint32_t, DownloadEntry> g_downloads;

BRDownloadInfo* MakeInfo(CefRefPtr<CefDownloadItem> item, BRTab* tab, NSString* suggested) {
  BRDownloadState state = BRDownloadStateInProgress;
  if (item->IsComplete()) state = BRDownloadStateComplete;
  else if (item->IsCanceled()) state = BRDownloadStateCanceled;
  else if (item->IsInterrupted()) state = BRDownloadStateInterrupted;
  else if (item->IsPaused()) state = BRDownloadStatePaused;
  NSString* path = Str(item->GetFullPath());
  NSString* name = suggested.length ? suggested : Str(item->GetSuggestedFileName());
  return [[BRDownloadInfo alloc] initWithId:item->GetId()
                                        url:[NSURL URLWithString:Str(item->GetURL())] ?: [NSURL URLWithString:@"about:blank"]
                              suggestedName:name
                                   fullPath:path.length ? path : nil
                              receivedBytes:item->GetReceivedBytes()
                                 totalBytes:item->GetTotalBytes()
                             bytesPerSecond:item->GetCurrentSpeed()
                                    percent:item->GetPercentComplete()
                                      state:state
                                        tab:tab];
}

BRDownloadInfo* WithState(BRDownloadInfo* i, BRDownloadState state) {
  return [[BRDownloadInfo alloc] initWithId:i.downloadId url:i.url suggestedName:i.suggestedName
                                   fullPath:i.fullPath receivedBytes:i.receivedBytes
                                 totalBytes:i.totalBytes bytesPerSecond:0 percent:i.percent
                                      state:state tab:i.tab];
}

bool IsFinal(BRDownloadState s) {
  return s == BRDownloadStateComplete || s == BRDownloadStateCanceled ||
         s == BRDownloadStateInterrupted;
}

bool PathTaken(NSString* path) {
  NSFileManager* fm = [NSFileManager defaultManager];
  if ([fm fileExistsAtPath:path] || [fm fileExistsAtPath:[path stringByAppendingString:@".crdownload"]])
    return true;
  for (auto& kv : g_downloads) {
    if (kv.second.reserved_path == path.UTF8String) return true;
  }
  return false;
}

// "name.ext", "name (1).ext", ... avoiding files on disk and downloads in flight.
NSString* UniquePath(NSURL* dir, NSString* suggested) {
  NSString* name = suggested.lastPathComponent;
  if (name.length == 0 || [name isEqualToString:@"."] || [name isEqualToString:@".."]) name = @"download";
  NSString* base = name.stringByDeletingPathExtension;
  NSString* ext = name.pathExtension;
  NSString* path = [dir.path stringByAppendingPathComponent:name];
  for (int i = 1; PathTaken(path) && i < 10000; ++i) {
    NSString* n = ext.length ? [NSString stringWithFormat:@"%@ (%d).%@", base, i, ext]
                             : [NSString stringWithFormat:@"%@ (%d)", base, i];
    path = [dir.path stringByAppendingPathComponent:n];
  }
  return path;
}

// Holder shared by the decide block: guarantees call-once and cancels if the block is dropped.
}  // namespace

@interface BRDownloadDecision : NSObject
@property (nonatomic) BOOL called;
@property (nonatomic, copy) void (^action)(NSURL* _Nullable, BOOL);
@end
@implementation BRDownloadDecision
- (void)dealloc {
  if (!_called && _action) {
    void (^a)(NSURL*, BOOL) = _action;
    dispatch_async(dispatch_get_main_queue(), ^{ a(nil, NO); });
  }
}
@end

namespace {

class DownloadHandler : public BRDownloadHandlerBase {
 public:
  explicit DownloadHandler(BRTab* tab) : tab_(tab) {}

  bool CanDownload(CefRefPtr<CefBrowser>, const CefString&, const CefString&) override {
    return true;
  }

  bool OnBeforeDownload(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                        const CefString& suggested_name,
                        CefRefPtr<CefBeforeDownloadCallback> callback) override {
    CEF_REQUIRE_UI_THREAD();
    id<BRDownloadDelegate> delegate = g_download_delegate;
    if (!delegate) return false;  // Alloy cancels
    uint32_t did = item->GetId();
    NSString* suggested = Str(suggested_name);
    DownloadEntry& e = g_downloads[did];
    e.info = MakeInfo(item, tab_, suggested);
    BRDownloadInfo* info = e.info;

    // decide may run synchronously inside the delegate call: then a cancel can be answered by
    // returning false. Later cancels must go through the item callback.
    auto sync_state = std::make_shared<std::pair<bool, bool>>(true, false);  // {inside, cancelled}
    BRDownloadDecision* decision = [[BRDownloadDecision alloc] init];
    decision.action = ^(NSURL* dir, BOOL showDialog) {
      auto it = g_downloads.find(did);
      if (it == g_downloads.end()) {
        if (!dir) sync_state->second = true;
        return;
      }
      if (!dir) {
        if (sync_state->first) {
          sync_state->second = true;
        } else {
          // Alloy offers no cancel on the before-download callback: start with defaults and
          // cancel as soon as an item callback exists.
          it->second.cancel_when_possible = true;
          it->second.decided = true;
          if (it->second.item_cb) it->second.item_cb->Cancel();
          callback->Continue(CefString(), false);
        }
        return;
      }
      NSString* path = UniquePath(dir, suggested);
      it->second.reserved_path = path.UTF8String;
      it->second.decided = true;
      callback->Continue(CefString(path.UTF8String), showDialog);
      // Forward the latest snapshot now that the decision is made (if the path is known).
      auto again = g_downloads.find(did);
      if (again != g_downloads.end() && again->second.info.fullPath) {
        [g_download_delegate downloadDidUpdate:again->second.info];
      }
    };
    void (^decide)(NSURL*, BOOL) = ^(NSURL* dir, BOOL showDialog) {
      if (decision.called) return;
      decision.called = YES;
      decision.action(dir, showDialog);
    };
    [delegate downloadWantsToStart:info decide:decide];
    sync_state->first = false;
    if (sync_state->second) {
      g_downloads.erase(did);
      return false;  // cancel
    }
    return true;
  }

  void OnDownloadUpdated(CefRefPtr<CefBrowser>, CefRefPtr<CefDownloadItem> item,
                         CefRefPtr<CefDownloadItemCallback> callback) override {
    CEF_REQUIRE_UI_THREAD();
    uint32_t did = item->GetId();
    DownloadEntry& e = g_downloads[did];
    e.item_cb = callback;
    NSString* suggested = e.info ? e.info.suggestedName : nil;
    BRDownloadInfo* info = MakeInfo(item, tab_, suggested);
    e.info = info;  // latest snapshot, kept even while the start decision is pending
    if (e.cancel_when_possible) {
      // Declined via decide(nil) after the before-download callback was already answered.
      if (item->IsComplete()) {
        NSString* path = Str(item->GetFullPath());
        if (path.length) [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
      } else if (item->IsInProgress()) {
        callback->Cancel();
        return;  // entry stays until the final (canceled) update
      }
      if (IsFinal(info.state)) g_downloads.erase(did);
      return;
    }
    // Nothing reaches the UI before the decision was made and the destination is known.
    if (!e.decided || !info.fullPath) return;
    if (IsFinal(info.state)) g_downloads.erase(did);  // e is dangling from here
    [g_download_delegate downloadDidUpdate:info];
  }

  void TabClosed() override {
    // CEF does not stop downloads when the browser is destroyed, but it no longer reports
    // them to us: cancel them now (browser still alive here) and tell the UI.
    std::vector<uint32_t> ids;
    for (auto& kv : g_downloads) {
      BRDownloadInfo* i = kv.second.info;
      if (i && i.tab == tab_ && !IsFinal(i.state)) ids.push_back(kv.first);
    }
    for (uint32_t did : ids) {
      DownloadEntry entry = g_downloads[did];
      g_downloads.erase(did);  // also releases the reserved path
      if (entry.item_cb) entry.item_cb->Cancel();
      if (entry.decided && !entry.cancel_when_possible && entry.info.fullPath) {
        [g_download_delegate downloadDidUpdate:WithState(entry.info, BRDownloadStateCanceled)];
      }
    }
  }

 private:
  __weak BRTab* tab_;
  IMPLEMENT_REFCOUNTING(DownloadHandler);
  DISALLOW_COPY_AND_ASSIGN(DownloadHandler);
};

// MARK: - Permissions

constexpr uint64_t kMediaIdBit = 1ULL << 63;
uint64_t g_next_media_id = 0;  // global: media request ids are unique across all tabs

class PermissionHandler : public BRPermissionHandlerBase {
 public:
  explicit PermissionHandler(BRTab* tab) : tab_(tab) {}

  bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser>, CefRefPtr<CefFrame>,
                                      const CefString& origin, uint32_t requested,
                                      CefRefPtr<CefMediaAccessCallback> callback) override {
    CEF_REQUIRE_UI_THREAD();
    const uint32_t desktop = CEF_MEDIA_PERMISSION_DESKTOP_AUDIO_CAPTURE |
                             CEF_MEDIA_PERMISSION_DESKTOP_VIDEO_CAPTURE;
    if ((requested & desktop) || requested == CEF_MEDIA_PERMISSION_NONE) {
      callback->Continue(CEF_MEDIA_PERMISSION_NONE);  // screen capture is not offered
      return true;
    }
    BRPermissionKind kinds = 0;
    if (requested & CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE) kinds |= BRPermissionMicrophone;
    if (requested & CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE) kinds |= BRPermissionCamera;
    uint64_t rid = kMediaIdBit | ++g_next_media_id;
    Pending p;
    p.media = callback;
    p.requested = requested;
    pending_[rid] = p;
    Ask(rid, kinds, Str(origin));
    return true;
  }

  bool OnShowPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t prompt_id, const CefString& origin,
                              uint32_t requested,
                              CefRefPtr<CefPermissionPromptCallback> callback) override {
    CEF_REQUIRE_UI_THREAD();
    // Notifications have no UI in Alloy: deny. Mixed with others, ask about the rest.
    uint32_t rest = requested & ~static_cast<uint32_t>(CEF_PERMISSION_TYPE_NOTIFICATIONS);
    if (rest == 0) {
      callback->Continue(CEF_PERMISSION_RESULT_DENY);
      return true;
    }
    BRPermissionKind kinds = 0;
    if (rest & CEF_PERMISSION_TYPE_GEOLOCATION) kinds |= BRPermissionGeolocation;
    if (rest & CEF_PERMISSION_TYPE_CLIPBOARD) kinds |= BRPermissionClipboard;
    if (rest & CEF_PERMISSION_TYPE_MULTIPLE_DOWNLOADS) kinds |= BRPermissionMultipleDownloads;
    const uint32_t known = CEF_PERMISSION_TYPE_GEOLOCATION | CEF_PERMISSION_TYPE_CLIPBOARD |
                           CEF_PERMISSION_TYPE_MULTIPLE_DOWNLOADS;
    if (rest & ~known) kinds |= BRPermissionOther;
    Pending p;
    p.prompt = callback;
    pending_[prompt_id] = p;
    Ask(prompt_id, kinds, Str(origin));
    return true;
  }

  void OnDismissPermissionPrompt(CefRefPtr<CefBrowser>, uint64_t prompt_id,
                                 cef_permission_request_result_t) override {
    CEF_REQUIRE_UI_THREAD();
    auto it = pending_.find(prompt_id);
    if (it == pending_.end()) return;
    pending_.erase(it);
    NotifyCancelled(prompt_id);
  }

  void CancelAll() override {
    std::map<uint64_t, Pending> all;
    all.swap(pending_);
    for (auto& kv : all) {
      if (kv.second.media) kv.second.media->Continue(CEF_MEDIA_PERMISSION_NONE);
      if (kv.second.prompt) kv.second.prompt->Continue(CEF_PERMISSION_RESULT_DISMISS);
      NotifyCancelled(kv.first);
    }
  }

 private:
  struct Pending {
    CefRefPtr<CefMediaAccessCallback> media;
    CefRefPtr<CefPermissionPromptCallback> prompt;
    uint32_t requested = 0;
  };

  void Answer(uint64_t rid, BRPermissionDecision d) {
    auto it = pending_.find(rid);
    if (it == pending_.end()) return;  // late or cancelled: ignored
    Pending p = it->second;
    pending_.erase(it);
    if (p.media) {
      // Partial grants are invalid: exactly what was requested, or nothing.
      p.media->Continue(d == BRPermissionDecisionAllow ? p.requested : CEF_MEDIA_PERMISSION_NONE);
    } else if (p.prompt) {
      p.prompt->Continue(d == BRPermissionDecisionAllow  ? CEF_PERMISSION_RESULT_ACCEPT
                         : d == BRPermissionDecisionDeny ? CEF_PERMISSION_RESULT_DENY
                                                         : CEF_PERMISSION_RESULT_DISMISS);
    }
  }

  void Ask(uint64_t rid, BRPermissionKind kinds, NSString* origin) {
    BRTab* tab = tab_;
    id<BRTabDelegate> d = tab.delegate;
    if (!tab || ![d respondsToSelector:@selector(tab:requestsPermission:origin:requestId:decide:)]) {
      Answer(rid, BRPermissionDecisionDeny);
      return;
    }
    CefRefPtr<PermissionHandler> self(this);
    std::shared_ptr<bool> called = std::make_shared<bool>(false);
    [d tab:tab requestsPermission:kinds origin:origin requestId:rid
       decide:^(BRPermissionDecision decision) {
         if (*called) return;
         *called = true;
         self->Answer(rid, decision);
       }];
  }

  void NotifyCancelled(uint64_t rid) {
    BRTab* tab = tab_;
    id<BRTabDelegate> d = tab.delegate;
    if (tab && [d respondsToSelector:@selector(tab:permissionRequestCancelled:)]) {
      [d tab:tab permissionRequestCancelled:rid];
    }
  }

  __weak BRTab* tab_;
  std::map<uint64_t, Pending> pending_;
  IMPLEMENT_REFCOUNTING(PermissionHandler);
  DISALLOW_COPY_AND_ASSIGN(PermissionHandler);
};

class CompletionCallback : public CefCompletionCallback {
 public:
  explicit CompletionCallback(void (^block)(void)) : block_(block) {}
  void OnComplete() override { Finish(); }
  void Finish() {
    void (^b)(void) = block_;
    block_ = nil;
    if (b) dispatch_async(dispatch_get_main_queue(), b);
  }

 private:
  void (^block_)(void);
  IMPLEMENT_REFCOUNTING(CompletionCallback);
};

class CookieCallback : public CefDeleteCookiesCallback {
 public:
  explicit CookieCallback(void (^block)(void)) : block_(block) {}
  void OnComplete(int) override {
    void (^b)(void) = block_;
    block_ = nil;
    if (b) dispatch_async(dispatch_get_main_queue(), b);
  }

 private:
  void (^block_)(void);
  IMPLEMENT_REFCOUNTING(CookieCallback);
};

}  // namespace

CefRefPtr<BRDownloadHandlerBase> BRMakeDownloadHandler(BRTab* tab) { return new DownloadHandler(tab); }
CefRefPtr<BRPermissionHandlerBase> BRMakePermissionHandler(BRTab* tab) {
  return new PermissionHandler(tab);
}

// MARK: - BREngine (downloads, browsing data)

id<BRDownloadDelegate> BRGetDownloadDelegate() { return g_download_delegate; }
void BRSetDownloadDelegate(id<BRDownloadDelegate> delegate) { g_download_delegate = delegate; }

void BRCancelDownload(uint32_t downloadId) {
  auto it = g_downloads.find(downloadId);
  if (it != g_downloads.end() && it->second.item_cb) it->second.item_cb->Cancel();
}

void BRPauseDownload(uint32_t downloadId) {
  auto it = g_downloads.find(downloadId);
  if (it != g_downloads.end() && it->second.item_cb) it->second.item_cb->Pause();
}

void BRResumeDownload(uint32_t downloadId) {
  auto it = g_downloads.find(downloadId);
  if (it != g_downloads.end() && it->second.item_cb) it->second.item_cb->Resume();
}

NSArray<BRDownloadInfo*>* BRActiveDownloads() {
  NSMutableArray* result = [NSMutableArray array];
  for (auto& kv : g_downloads) {  // std::map: ascending id, i.e. newest last
    if (kv.second.decided && !kv.second.cancel_when_possible && kv.second.info && !IsFinal(kv.second.info.state)) {
      [result addObject:kv.second.info];
    }
  }
  return result;
}

void BRClearCookies(void (^completion)(void)) {
  CefRefPtr<CefCookieManager> mgr = CefCookieManager::GetGlobalManager(nullptr);
  if (!mgr || !mgr->DeleteCookies(CefString(), CefString(), new CookieCallback(completion))) {
    if (completion) dispatch_async(dispatch_get_main_queue(), completion);
  }
}

void BRClearCache(void (^completion)(void)) {
  CefRefPtr<CefRequestContext> ctx = CefRequestContext::GetGlobalContext();
  if (!ctx) {
    if (completion) dispatch_async(dispatch_get_main_queue(), completion);
    return;
  }
  ctx->ClearHttpCache(new CompletionCallback(completion));
}
