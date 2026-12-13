// Public bridge header: plain Objective-C, no C++ or CEF types (Swift imports it).
// Contract: docs/architecture.md, "Downloads and permissions (Phase 3, week 6)".
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@class BRTab;

typedef NS_ENUM(NSInteger, BRDownloadState) {
  BRDownloadStateInProgress,
  BRDownloadStatePaused,
  BRDownloadStateComplete,
  BRDownloadStateCanceled,
  BRDownloadStateInterrupted,
};

/// Immutable snapshot of one download.
@interface BRDownloadInfo : NSObject
@property (nonatomic, readonly) uint32_t downloadId;
@property (nonatomic, readonly) NSURL *url;
@property (nonatomic, readonly, copy) NSString *suggestedName;
/// Final file path; nil until a destination was chosen.
@property (nonatomic, readonly, copy, nullable) NSString *fullPath;
@property (nonatomic, readonly) int64_t receivedBytes;
@property (nonatomic, readonly) int64_t totalBytes;        // 0 if unknown
@property (nonatomic, readonly) int64_t bytesPerSecond;
@property (nonatomic, readonly) NSInteger percent;         // -1 if unknown
@property (nonatomic, readonly) BRDownloadState state;
/// The tab that started it; nil once that tab has closed.
@property (nonatomic, readonly, weak, nullable) BRTab *tab;
- (instancetype)init NS_UNAVAILABLE;
@end

/// All calls on the main thread.
@protocol BRDownloadDelegate <NSObject>
/// A download wants to start. Call `decide` exactly once (now or later):
/// a directory → the bridge saves into it under a unique name ("name (1).ext");
/// nil → cancel. `showSaveDialog` YES lets the user pick the location instead.
- (void)downloadWantsToStart:(BRDownloadInfo *)info
                      decide:(void (^)(NSURL *_Nullable directory, BOOL showSaveDialog))decide;
/// Progress or state change (including the final one).
- (void)downloadDidUpdate:(BRDownloadInfo *)info;
@end

typedef NS_OPTIONS(NSUInteger, BRPermissionKind) {
  BRPermissionCamera            = 1 << 0,
  BRPermissionMicrophone        = 1 << 1,
  BRPermissionGeolocation       = 1 << 2,
  BRPermissionClipboard         = 1 << 3,
  BRPermissionMultipleDownloads = 1 << 4,
  BRPermissionOther             = 1 << 5,
};

typedef NS_ENUM(NSInteger, BRPermissionDecision) {
  BRPermissionDecisionAllow,
  BRPermissionDecisionDeny,
  BRPermissionDecisionDismiss,   // no answer (prompt closed); the page may ask again
};

NS_ASSUME_NONNULL_END
