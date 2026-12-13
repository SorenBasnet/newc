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
