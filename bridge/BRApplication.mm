#import "BRApplication.h"
#import "BREngine.h"

#include "include/cef_application_mac.h"

@interface BRApplication () <CefAppProtocol>
@end

@implementation BRApplication {
  BOOL _handlingSendEvent;
}

- (BOOL)isHandlingSendEvent {
  return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
  _handlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent *)event {
  CefScopedSendingEvent sendingEventScoper;
  // ⌘Q always goes through our quit sequence. Chrome's own windows (DevTools) would otherwise
  // take it as a key equivalent and start Chrome's exit path, after which our quit cannot finish
  // and the app hangs. Repeats (holding ⌘Q) are swallowed.
  if (event.type == NSEventTypeKeyDown &&
      (event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask &
       (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl |
        NSEventModifierFlagShift)) == NSEventModifierFlagCommand &&
      [event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"q"]) {
    if (!event.isARepeat) [self terminate:self];
    return;
  }
  [super sendEvent:event];
}

// Chromium needs an orderly shutdown through the message loop, so terminate: must not exit().
// The delegate's applicationShouldTerminate: is a veto hook only (NSTerminateLater unsupported).
- (void)terminate:(id)sender {
  // The delegate may show a modal confirmation that spins the run loop; ignore re-entrant calls.
  static BOOL deciding = NO;
  if (deciding) return;
  id<NSApplicationDelegate> d = self.delegate;
  if ([d respondsToSelector:@selector(applicationShouldTerminate:)]) {
    deciding = YES;
    NSApplicationTerminateReply reply = [d applicationShouldTerminate:self];
    deciding = NO;
    if (reply != NSTerminateNow) return;
  }
  [BREngine requestQuit];
}

@end
