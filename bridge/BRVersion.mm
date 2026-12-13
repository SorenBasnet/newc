#import "BRVersion.h"

#include "include/cef_version.h"

@implementation BRVersion
+ (NSString *)cefVersionString {
  return @CEF_VERSION;
}
@end
