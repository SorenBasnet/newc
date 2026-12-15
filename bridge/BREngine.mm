#import "BREngine.h"
#import "BRInternal.h"
#import "BRClientHandlers.h"

#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

#include "include/cef_app.h"
#include "include/cef_preference.h"
#include "include/cef_values.h"
#include "include/wrapper/cef_library_loader.h"

namespace {
// Lives until process exit; never destroyed before CefShutdown.
CefScopedLibraryLoader* g_loader = nullptr;
bool g_initialized = false;
bool g_shutdown = false;
bool g_quitting = false;
bool g_loop_quit = false;
bool g_offers_ai_meaning = false;  // main thread only
int g_devtools = 0;  // live DevTools browsers (not tabs); quit waits for them too
NSMutableArray<BRTab*>* g_tabs = nil;  // strong refs, main thread only

NSMutableArray<BRTab*>* Tabs() {
  if (!g_tabs) g_tabs = [NSMutableArray array];
  return g_tabs;
}

void QuitLoopIfDone() {
  if (g_quitting && !g_loop_quit && Tabs().count == 0 && g_devtools == 0) {
    g_loop_quit = true;
    if (g_initialized && !g_shutdown) CefQuitMessageLoop();
  }
}
}  // namespace

@implementation BREngine

+ (void)setOffersAIMeaning:(BOOL)offers { g_offers_ai_meaning = offers; }
+ (BOOL)offersAIMeaning { return g_offers_ai_meaning; }

+ (BOOL)loadFramework {
  if (g_loader) return YES;
  auto* loader = new CefScopedLibraryLoader();
  if (!loader->LoadInMain()) {
    delete loader;
    return NO;
  }
  g_loader = loader;
  return YES;
}

// Profile wipe (scheduleProfileWipeOnNextLaunch): the marker file lives in the app support
// directory. At launch, before CefInitialize, everything in that directory is deleted except
// the marker and our own *.json app files (history.json, permissions.json, ...). That removes
// the CEF profile ("Default": cookies, cache, local storage, ...) and CEF's root state files
// ("Local State", crash/shader caches, ...).
static NSString* const kWipeMarker = @"wipe-profile-on-next-launch";

static NSURL* SupportDir() {
  NSURL* support = [[NSFileManager defaultManager] URLForDirectory:NSApplicationSupportDirectory
                                                          inDomain:NSUserDomainMask
                                                 appropriateForURL:nil
                                                            create:YES
                                                             error:nil];
  return [support URLByAppendingPathComponent:@"newc" isDirectory:YES];
}

+ (id<BRDownloadDelegate>)downloadDelegate { return BRGetDownloadDelegate(); }
+ (void)setDownloadDelegate:(id<BRDownloadDelegate>)delegate { BRSetDownloadDelegate(delegate); }
+ (void)cancelDownload:(uint32_t)downloadId { BRCancelDownload(downloadId); }
+ (void)pauseDownload:(uint32_t)downloadId { BRPauseDownload(downloadId); }
+ (void)resumeDownload:(uint32_t)downloadId { BRResumeDownload(downloadId); }
+ (NSArray<BRDownloadInfo *> *)activeDownloads { return BRActiveDownloads(); }
+ (void)clearCookiesWithCompletion:(void (^)(void))completion { BRClearCookies(completion); }
+ (void)clearCacheWithCompletion:(void (^)(void))completion { BRClearCache(completion); }

+ (void)scheduleProfileWipeOnNextLaunch {
  NSURL* dir = SupportDir();
  if (!dir) return;
  [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES
                                            attributes:nil error:nil];
  [@"" writeToURL:[dir URLByAppendingPathComponent:kWipeMarker] atomically:YES
         encoding:NSUTF8StringEncoding error:nil];
}

// Exclusive advisory lock held for the whole process lifetime by every instance, so a second
// instance can neither wipe the profile under a running one nor be wiped by one.
static NSString* const kLockFile = @".newc-profile.lock";
static int g_lock_fd = -1;

static bool TakeProfileLock(NSURL* dir) {
  if (g_lock_fd >= 0) return true;
  int fd = open([dir URLByAppendingPathComponent:kLockFile].path.fileSystemRepresentation,
                O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  if (fd < 0) return false;
  if (flock(fd, LOCK_EX | LOCK_NB) != 0) {
    close(fd);
    return false;
  }
  g_lock_fd = fd;  // never closed: released by the OS at exit
  return true;
}

static void WipeProfileIfScheduled(NSURL* dir) {
  NSFileManager* fm = [NSFileManager defaultManager];
  NSURL* marker = [dir URLByAppendingPathComponent:kWipeMarker];
  if (![fm fileExistsAtPath:marker.path]) return;
  for (NSURL* item in [fm contentsOfDirectoryAtURL:dir includingPropertiesForKeys:nil options:0 error:nil]) {
    if ([item.lastPathComponent isEqualToString:kWipeMarker]) continue;
    if ([item.lastPathComponent isEqualToString:kLockFile]) continue;
    if ([item.pathExtension isEqualToString:@"json"]) continue;
    [fm removeItemAtURL:item error:nil];
  }
  [fm removeItemAtURL:marker error:nil];
}

+ (BOOL)initializeWithArgc:(int)argc argv:(char **)argv {
  if (!g_loader || g_initialized) return NO;
  CefMainArgs main_args(argc, argv);
  CefSettings settings;
  NSURL* support = [[NSFileManager defaultManager] URLForDirectory:NSApplicationSupportDirectory
                                                          inDomain:NSUserDomainMask
                                                 appropriateForURL:nil
                                                            create:YES
                                                             error:nil];
  if (support) {
    NSURL* dir = [support URLByAppendingPathComponent:@"newc" isDirectory:YES];
    [[NSFileManager defaultManager] createDirectoryAtURL:dir
                             withIntermediateDirectories:YES
                                              attributes:nil
                                                   error:nil];
    // Wipe only while holding the profile lock; otherwise keep the marker for a later launch.
    if (TakeProfileLock(dir)) WipeProfileIfScheduled(dir);
    CefString(&settings.root_cache_path).FromString(dir.path.UTF8String);
    CefString(&settings.cache_path).FromString([dir URLByAppendingPathComponent:@"Default"].path.UTF8String);
  }
#if !defined(CEF_USE_SANDBOX)
  settings.no_sandbox = true;
#endif
  if (!CefInitialize(main_args, settings, nullptr, nullptr)) {
    // Most common cause: another newc instance already owns root_cache_path.
    NSLog(@"newc: CefInitialize failed (is another newc instance already running?)");
    return NO;
  }
  g_initialized = true;
  // Chrome's "Hold ⌘Q to Quit" panel (reached when a DevTools window is key) runs its own
  // modal loop; our quit sequence then completes underneath it and the app freezes with the
  // panel up. newc has its own quit flow (BRApplication terminate:), so turn the feature off.
  // Global (local state) preference; set once the message loop is running (UI thread ready).
  dispatch_async(dispatch_get_main_queue(), ^{
    CefRefPtr<CefPreferenceManager> prefs = CefPreferenceManager::GetGlobalPreferenceManager();
    CefRefPtr<CefValue> off = CefValue::Create();
    off->SetBool(false);
    CefString error;
    if (!prefs || !prefs->HasPreference("browser.confirm_to_quit") ||
        !prefs->SetPreference("browser.confirm_to_quit", off, error)) {
      NSLog(@"newc: could not turn off confirm-to-quit: %s", error.ToString().c_str());
    }
  });
  return YES;
}

+ (void)runMessageLoop {
  if (!g_initialized || g_shutdown) return;
  CefRunMessageLoop();
}

+ (void)shutdown {
  if (!g_initialized || g_shutdown) return;
  g_shutdown = true;
  CefShutdown();
}

+ (void)requestQuit {
  if (g_shutdown || g_loop_quit) return;
  // Not latched: calling again re-issues close on tabs that are still alive (e.g. after a
  // beforeunload cancel). Closing an already-closing tab is harmless.
  g_quitting = true;
  // Copy: closing can synchronously unregister tabs.
  for (BRTab* tab in [Tabs() copy]) [tab br_closeForQuit];
  QuitLoopIfDone();
}

+ (void)registerTab:(BRTab *)tab {
  if (![Tabs() containsObject:tab]) [Tabs() addObject:tab];
}

+ (void)unregisterTab:(BRTab *)tab {
  [Tabs() removeObjectIdenticalTo:tab];
  QuitLoopIfDone();
}

+ (void)devToolsBrowserOpened { g_devtools++; }

+ (void)devToolsBrowserClosed {
  if (g_devtools > 0) g_devtools--;
  QuitLoopIfDone();
}

+ (void)quitCancelled {
  if (!g_loop_quit) g_quitting = NO;
}

+ (NSArray<BRTab *> *)liveTabs {
  return [Tabs() copy];
}

+ (BOOL)isQuitting {
  return g_quitting;
}

@end
