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
- (void)terminate:(id)sender {
  [BREngine requestQuit];
}

@end
