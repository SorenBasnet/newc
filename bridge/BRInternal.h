// Bridge-internal header (Objective-C only, no CEF/C++ types). Not in the bridging header.
#import "BREngine.h"
#import "BRTab.h"

NS_ASSUME_NONNULL_BEGIN

@interface BREngine (Internal)
/// Live-tab registry. The registry holds each tab strongly from init until it is closed.
+ (void)registerTab:(BRTab *)tab;
+ (void)unregisterTab:(BRTab *)tab;   // also completes a pending quit when the set empties
+ (BOOL)isQuitting;
+ (NSArray<BRTab *> *)liveTabs;   // snapshot, main thread
/// DevTools browsers are counted separately from tabs; quit waits for the count to reach 0.
+ (void)devToolsBrowserOpened;
+ (void)devToolsBrowserClosed;   // also completes a pending quit
/// A tab's close was cancelled (beforeunload "Stay"): abandon the quit in progress.
+ (void)quitCancelled;
@end

@interface BRTab (Internal)
/// Close regardless of browser state (used by the quit flow). Main thread.
- (void)br_closeForQuit;
@end

NS_ASSUME_NONNULL_END
