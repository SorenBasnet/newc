#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Placeholder proving Swift -> ObjC++ -> CEF header plumbing.
@interface BRVersion : NSObject
/// CEF_VERSION from include/cef_version.h (compile-time).
+ (NSString *)cefVersionString;
@end

NS_ASSUME_NONNULL_END
