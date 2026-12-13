#import "BREngine.h"
#import "BRInternal.h"

#include "include/cef_app.h"
#include "include/wrapper/cef_library_loader.h"

namespace {
// Lives until process exit; never destroyed before CefShutdown.
CefScopedLibraryLoader* g_loader = nullptr;
bool g_initialized = false;
bool g_shutdown = false;
bool g_quitting = false;
bool g_loop_quit = false;
NSMutableArray<BRTab*>* g_tabs = nil;  // strong refs, main thread only

NSMutableArray<BRTab*>* Tabs() {
  if (!g_tabs) g_tabs = [NSMutableArray array];
  return g_tabs;
}

void QuitLoopIfDone() {
  if (g_quitting && !g_loop_quit && Tabs().count == 0) {
    g_loop_quit = true;
    if (g_initialized && !g_shutdown) CefQuitMessageLoop();
  }
}
}  // namespace

@implementation BREngine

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
