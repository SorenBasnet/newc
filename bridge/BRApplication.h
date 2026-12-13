// Public bridge header: plain Objective-C, no C++ or CEF types (Swift imports it).
// NSApplication subclass required by CEF (implements CefAppProtocol in BRApplication.mm).
// Must be the first AppKit object created: `_ = BRApplication.shared` in main.swift.
// -terminate: does not exit. It first asks NSApp.delegate -applicationShouldTerminate: (if
// implemented): NSTerminateNow → +[BREngine requestQuit]; NSTerminateCancel (or Later, which is
// not supported) → nothing happens. Without the method it calls +[BREngine requestQuit] directly.
#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface BRApplication : NSApplication
@end

NS_ASSUME_NONNULL_END
