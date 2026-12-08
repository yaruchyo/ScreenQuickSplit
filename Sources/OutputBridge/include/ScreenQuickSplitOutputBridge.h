#import "VirtualDisplay.h"

NS_ASSUME_NONNULL_BEGIN
// Unknown observations are NSNull, never silently converted to a negative result.
NSDictionary *ScreenQuickSplitOutputPreflight(void);
NSDictionary *ScreenQuickSplitOutputDisplayRole(CGDirectDisplayID display);
NSDictionary *ScreenQuickSplitOutputObserve(CGDirectDisplayID display, uint32_t serial, CGWindowID window);
// The expensive process/window inventory used by Observe's source_exclusive.
BOOL ScreenQuickSplitOutputSourceExclusive(CGWindowID window);
int32_t ScreenQuickSplitOutputSetIndependent(CGDirectDisplayID display, BOOL enabled);
BOOL ScreenQuickSplitOutputSelectOwnProcess(CGDirectDisplayID display, BOOL enabled);
int32_t ScreenQuickSplitOutputSetPresentation(CGDirectDisplayID display, BOOL enabled);
NS_ASSUME_NONNULL_END
