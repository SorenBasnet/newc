// Bridge-internal (C++/CEF allowed; only included from bridge/*.mm).
// Per-tab download and permission handlers, implemented in BRDownloads.mm.
#import <Foundation/Foundation.h>
#import "BRDownloads.h"
#include "include/cef_download_handler.h"
#include "include/cef_permission_handler.h"

@class BRTab;

class BRDownloadHandlerBase : public CefDownloadHandler {
 public:
  /// The tab's browser is gone: downloads it started will not report again.
  virtual void TabClosed() = 0;
};

class BRPermissionHandlerBase : public CefPermissionHandler {
 public:
  /// Answer every pending request (deny/dismiss) and notify the delegate. Call before the tab's
  /// tabDidClose: so the UI can remove prompts.
  virtual void CancelAll() = 0;
};

CefRefPtr<BRDownloadHandlerBase> BRMakeDownloadHandler(BRTab* tab);
CefRefPtr<BRPermissionHandlerBase> BRMakePermissionHandler(BRTab* tab);

// Download/browsing-data state behind the BREngine class methods (main thread).
id<BRDownloadDelegate> BRGetDownloadDelegate();
void BRSetDownloadDelegate(id<BRDownloadDelegate> delegate);
void BRCancelDownload(uint32_t downloadId);
void BRPauseDownload(uint32_t downloadId);
void BRResumeDownload(uint32_t downloadId);
NSArray<BRDownloadInfo*>* BRActiveDownloads();
void BRClearCookies(void (^completion)(void));
void BRClearCache(void (^completion)(void));
