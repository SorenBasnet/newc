// Public bridge header: plain Objective-C, no C++ or CEF types (Swift imports it).
// Contract: docs/architecture.md, "Engine lifecycle".
#import <Foundation/Foundation.h>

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

/// Close all live tabs, then quit the message loop. Safe to call repeatedly: each call
/// re-issues close on tabs still alive (e.g. after the user chose "Stay").
+ (void)requestQuit;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
