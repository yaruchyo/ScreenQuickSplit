// Read-only view of the classification used by macOS display-management code.
// No setters, topology changes, capture requests, or presentation attachments.
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <dlfcn.h>

@interface NSObject (DisplayRoleReadOnly)
+ (id)sharedMgr;
- (NSArray *)displays;
- (NSArray *)independentOutputDisplays;
- (int)displayID;
- (BOOL)isTV;
- (BOOL)isProjector;
- (BOOL)isBuiltIn;
- (BOOL)isAirPlayDisplay;
- (BOOL)isSidecarDisplay;
@end

static NSArray *readDisplays(NSArray *displays) {
    NSMutableArray *result = [NSMutableArray array];
    for (id display in displays) {
        if (![display respondsToSelector:@selector(displayID)]) continue;
        CGDirectDisplayID did = (CGDirectDisplayID)[display displayID];
        NSMutableDictionary *row = [@{
            @"id": @(did), @"vendor": @(CGDisplayVendorNumber(did)),
            @"product": @(CGDisplayModelNumber(did)),
            @"main": @(CGDisplayIsMain(did) != 0),
            @"active": @(CGDisplayIsActive(did) != 0),
            @"mirror_of": @(CGDisplayMirrorsDisplay(did))
        } mutableCopy];
        // Gate absent selectors rather than equating an unavailable property to false.
        if ([display respondsToSelector:@selector(isTV)]) row[@"is_tv"] = @([display isTV]);
        if ([display respondsToSelector:@selector(isProjector)]) row[@"is_projector"] = @([display isProjector]);
        if ([display respondsToSelector:@selector(isBuiltIn)]) row[@"builtin"] = @([display isBuiltIn]);
        if ([display respondsToSelector:@selector(isAirPlayDisplay)]) row[@"airplay"] = @([display isAirPlayDisplay]);
        if ([display respondsToSelector:@selector(isSidecarDisplay)]) row[@"sidecar"] = @([display isSidecarDisplay]);
        CGRect bounds = CGDisplayBounds(did);
        row[@"bounds"] = @[@(bounds.origin.x), @(bounds.origin.y), @(bounds.size.width), @(bounds.size.height)];
        CGDisplayModeRef mode = CGDisplayCopyDisplayMode(did);
        if (mode) { row[@"hz"] = @(CGDisplayModeGetRefreshRate(mode)); CFRelease(mode); }
        [result addObject:row];
    }
    return result;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        void *framework = dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_LAZY);
        Class managerClass = NSClassFromString(@"MPDisplayMgr");
        if (!framework || !managerClass || ![managerClass respondsToSelector:@selector(sharedMgr)]) {
            fprintf(stderr, "Read-only MonitorPanel classification query unavailable.\n");
            return 2;
        }
        @try {
            id manager = [managerClass sharedMgr];
            if (![manager respondsToSelector:@selector(displays)]) return 2;
            NSArray *screens = [[NSScreen screens] valueForKeyPath:@"deviceDescription.NSScreenNumber"];
            NSDictionary *report = @{
                @"source": @"MonitorPanel read-only getters (private API)",
                @"displays": readDisplays([manager displays]),
                @"independent_outputs": [manager respondsToSelector:@selector(independentOutputDisplays)] ?
                    readDisplays([manager independentOutputDisplays]) : @[],
                @"nsscreen_ids": screens ?: @[]
            };
            NSError *error = nil;
            NSData *json = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingSortedKeys error:&error];
            if (!json) { fprintf(stderr, "Cannot encode classification.\n"); return 2; }
            fwrite(json.bytes, 1, json.length, stdout);
            fputc('\n', stdout);
        } @catch (NSException *exception) {
            fprintf(stderr, "Classification query failed: %s\n", exception.reason.UTF8String);
            return 2;
        }
    }
    return 0;
}
