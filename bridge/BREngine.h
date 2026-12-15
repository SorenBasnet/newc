// Public bridge header: plain Objective-C, no C++ or CEF types (Swift imports it).
// Contract: docs/architecture.md, "Engine lifecycle".
#import <Foundation/Foundation.h>
#import "BRDownloads.h"

NS_ASSUME_NONNULL_BEGIN

@interface BREngine : NSObject

/// Load the CEF framework (CefScopedLibraryLoader::LoadInMain). Call first in main.
+ (BOOL)loadFramework;

/// CefInitialize. Call after `BRApplication.shared` exists. NO = fatal, exit.
+ (BOOL)initializeWithArgc:(int)argc argv:(char *_Nullable *_Nonnull)argv;

/// CefRunMessageLoop(). Blocks until the quit flow finishes.
+ (void)runMessageLoop;

/// CefShutdown(). Only after runMessageLoop returns.
+ (void)shutdown;

/// Receives every download (main thread). Weak.
@property (class, nonatomic, weak, nullable) id<BRDownloadDelegate> downloadDelegate;
+ (void)cancelDownload:(uint32_t)downloadId;
+ (void)pauseDownload:(uint32_t)downloadId;
+ (void)resumeDownload:(uint32_t)downloadId;
/// Downloads in progress or paused, newest last.
+ (NSArray<BRDownloadInfo *> *)activeDownloads;

/// Browsing data. Completion blocks run on the main thread.
+ (void)clearCookiesWithCompletion:(nullable void (^)(void))completion;
+ (void)clearCacheWithCompletion:(nullable void (^)(void))completion;
/// Delete the whole profile (cookies, cache, site storage) at the next launch, before CEF starts.
+ (void)scheduleProfileWipeOnNextLaunch;

/// Whether the page context menu offers "AI Meaning" for a text selection. Main thread, default NO.
+ (void)setOffersAIMeaning:(BOOL)offers;
+ (BOOL)offersAIMeaning;

/// Close all live tabs, then quit the message loop. Safe to call repeatedly: each call
/// re-issues close on tabs still alive (e.g. after the user chose "Stay").
+ (void)requestQuit;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
