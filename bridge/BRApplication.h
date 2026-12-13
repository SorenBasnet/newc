// Public bridge header: plain Objective-C, no C++ or CEF types (Swift imports it).
// NSApplication subclass required by CEF (implements CefAppProtocol in BRApplication.mm).
// Must be the first AppKit object created: `_ = BRApplication.shared` in main.swift.
// -terminate: does not exit; it calls +[BREngine requestQuit].
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface BRApplication : NSApplication
@end

NS_ASSUME_NONNULL_END
