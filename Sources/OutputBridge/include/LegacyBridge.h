#import "VirtualDisplay.h"

NS_ASSUME_NONNULL_BEGIN
// Unknown observations are NSNull, never silently converted to a negative result.
NSDictionary *DQSLegacyPreflight(void);
NSDictionary *DQSLegacyObserve(CGDirectDisplayID display, uint32_t serial, CGWindowID window);
int32_t DQSLegacySetIndependent(CGDirectDisplayID display, BOOL enabled);
BOOL DQSLegacySelectOwnProcess(CGDirectDisplayID display, BOOL enabled);
int32_t DQSLegacySetPresentation(CGDirectDisplayID display, BOOL enabled);
NS_ASSUME_NONNULL_END
