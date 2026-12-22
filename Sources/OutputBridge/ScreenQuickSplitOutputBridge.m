#import "ScreenQuickSplitOutputBridge.h"
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>
#import <dlfcn.h>
#import <libproc.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <sys/sysctl.h>

// Exported entry points only. Addresses in research are never called directly.
// Pinned to the reviewed image bytes for this output provider.
typedef int32_t (*Connection)(void);
typedef int32_t (*Begin)(void **);
typedef int32_t (*Independent)(void *, uint32_t, bool);
typedef int32_t (*Complete)(void *, int32_t);
typedef int32_t (*Cancel)(void *);
typedef void (*AppName)(int32_t, uint32_t, const char *);
typedef int32_t (*Present)(int32_t, uint32_t, bool);
typedef bool (*IsPresent)(uint32_t);

@interface NSObject (ScreenQuickSplitOutputReadback)
+ (id)sharedMgr;
- (NSArray *)independentOutputDisplays;
- (NSArray *)displays;
- (uint32_t)displayID;
- (BOOL)isTV;
@end

static void *sky;
static BOOL verified;
static const char *rendererName = "ScreenQuickSplitHelper";
// WindowServer attributes windows to the bundle display name, not its executable.
// Keep these distinct; the carrier selector uses the observed owner name.
static const char *rendererWindowOwner = "Screen Quick Split Helper";
static NSString *hex(const unsigned char *bytes, NSUInteger length) {
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < length; i++) [result appendFormat:@"%02x", bytes[i]];
    return result;
}

static id manager(void) {
    static void *library;
    if (!library) library = dlopen("/System/Library/PrivateFrameworks/MonitorPanel.framework/MonitorPanel", RTLD_NOW);
    Class type = NSClassFromString(@"MPDisplayMgr");
    return library && [type respondsToSelector:@selector(sharedMgr)] ? [type sharedMgr] : nil;
}

NSDictionary *ScreenQuickSplitOutputPreflight(void) {
    verified = NO;
    @try {
        char build[128] = {0}; size_t size = sizeof(build);
        // Build numbers are diagnostic only. Match the loaded binaries as a unit.
        NSString *buildID = sysctlbyname("kern.osversion", build, &size, NULL, 0) ? @"unknown" : @(build);
        sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight", RTLD_NOW);
        void *core = dlopen("/System/Library/Frameworks/CoreDisplay.framework/Versions/A/CoreDisplay", RTLD_NOW);
        if (!sky || !core) return @{@"available": @NO, @"error": @"Output frameworks unavailable."};
        NSMutableDictionary *images = [NSMutableDictionary dictionary];
        for (uint32_t i = 0; i < _dyld_image_count(); i++) {
            NSString *path = @(_dyld_get_image_name(i));
            if (![path hasSuffix:@"/SkyLight"] && ![path hasSuffix:@"/CoreDisplay"]) continue;
            const struct mach_header_64 *header = (const void *)_dyld_get_image_header(i);
            if (header->magic != MH_MAGIC_64) continue;
            const uint8_t *cursor = (const void *)(header + 1);
            const uint8_t *end = cursor + header->sizeofcmds;
            for (uint32_t j = 0; j < header->ncmds; j++) {
                if (cursor + sizeof(struct load_command) > end) break;
                const struct load_command *command = (const void *)cursor;
                if (command->cmdsize < sizeof(*command) || cursor + command->cmdsize > end) break;
                if (command->cmd == LC_UUID && command->cmdsize >= sizeof(struct uuid_command))
                    images[path.lastPathComponent] = hex(((const struct uuid_command *)cursor)->uuid, 16);
                cursor += command->cmdsize;
            }
        }
        typedef struct { const char *name; CC_LONG length; const char *hash; } Export;
        static const Export original[] = {
            {"SLSMainConnectionID", 92, "4d98f15810e67e06653ca81a7e8c2f3c7deb8d13532f8900a03bc9e73b611d20"},
            {"SLSBeginDisplayConfiguration", 148, "97d9f40fbf2ad414368559f1e3835ef428799f8c85c0388f277bd3d6dfc7598f"},
            {"SLSConfigureDisplayIndependentOutput", 272, "6ad5225f2eb1d9cd26bb00bdb9594c1372c27640749ff513584527aeeee21ac7"},
            {"SLSCompleteDisplayConfigurationWithOption", 2112, "5e01377bca78f36ad925b9510e78587210ce37238e573d86b6dd3ecf71aa571a"},
            {"SLSCancelDisplayConfiguration", 100, "ace624b831227862ee4a164d4593c93a99c860961cabe6a5695196e35120d359"},
            {"SLSSetPresentationDisplayApp", 424, "fdba752c1143d32ea4d0be2bc9dd4424b7845cc1433f1e7d079fe5361deaae21"},
            {"SLSSetPresentationDisplay", 68, "f92c9d40def62d985e0894c0237bbe822152f5c5b7033b4655874a54251b1774"},
            {"SLSIsPresentationDisplay", 368, "1be414e19460d7aa9d31ba3f7dc08cc52510041a24be73b6857432a351591258"},
        };
        static const Export updated[] = {
            {"SLSMainConnectionID", 92, "1273f41a0f5025df9560f3629d5c8ea81d30f432df2997e462cef54bccf8ecd3"},
            {"SLSBeginDisplayConfiguration", 148, "1cff7b72f776c8c537bc7787e43589537818d5ec80f2e4a0817340e3f8b11153"},
            {"SLSConfigureDisplayIndependentOutput", 272, "6313de2abc470d62a9ca6f054bb613f76ea44d91254f7815fc8032bf12873562"},
            {"SLSCompleteDisplayConfigurationWithOption", 2104, "9424ba2d27ade09bc6ae8876bbe69ffe8f8bfdb9b4d3364e19bb99b3c62e6a7f"},
            {"SLSCancelDisplayConfiguration", 100, "f40078ce6f09dc2304d2fda9b60ebdde6b95fe7b295a3aae29e6b03663facf56"},
            {"SLSSetPresentationDisplayApp", 424, "f67a2c3e7b26285560649bfeba41f6d8d1e022fefeb2e303200a81be279ea6e0"},
            {"SLSSetPresentationDisplay", 68, "bcc3d726b972af3c400eef1503f7f76071b4935bb0971fb2f1a5dab9560c8900"},
            {"SLSIsPresentationDisplay", 368, "c4d52888a28acbf9a7dbead072f32e6a0a4068d87380f4795635a493bef60389"},
        };
        _Static_assert(sizeof(original) == sizeof(updated), "Incomplete output profile");
        const Export *exports;
        if ([images[@"SkyLight"] isEqual:@"1ad26afbb313308695f043fc18b8fbca"] &&
            [images[@"CoreDisplay"] isEqual:@"d513002dad2f3cc1a37181b9162d9939"]) {
            exports = original;
        } else if ([images[@"SkyLight"] isEqual:@"73dfedc1d7db372d8c2c804239cf94c9"] &&
                   [images[@"CoreDisplay"] isEqual:@"4d4c93a66f2334ae84e4095a84746d74"]) {
            exports = updated;
        } else {
            return @{@"available": @NO, @"error": [NSString stringWithFormat:
                @"Unrecognized display frameworks on macOS build %@. Check for a Screen Quick Split update.", buildID]};
        }
        const NSUInteger count = sizeof(original) / sizeof(original[0]);
        for (NSUInteger i = 0; i < count; i++) {
            const void *function = dlsym(sky, exports[i].name);
            unsigned char digest[CC_SHA256_DIGEST_LENGTH];
            if (!function) return @{@"available": @NO, @"error": @"Missing output export."};
            CC_SHA256(function, exports[i].length, digest);
            if (![hex(digest, sizeof(digest)) isEqual:@(exports[i].hash)])
                return @{@"available": @NO, @"error": @"Output code differs from reviewed bytes."};
        }
        char actual[PROC_PIDPATHINFO_MAXSIZE] = {0};
        if (proc_name(getpid(), actual, sizeof(actual)) <= 0 || strcmp(actual, rendererName) ||
            ![NSProcessInfo.processInfo.processName isEqual:@(rendererName)] ||
            ![[NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"]
                isEqual:@(rendererWindowOwner)])
            return @{@"available": @NO, @"error": @"Launch the isolated Screen Quick Split Helper."};
        id mgr = manager();
        if (![mgr respondsToSelector:@selector(independentOutputDisplays)] ||
            ![mgr respondsToSelector:@selector(displays)])
            return @{@"available": @NO, @"error": @"Independent-output readback is unavailable."};
        verified = YES;
        return @{@"available": @YES, @"build": buildID, @"images": images,
                 @"verified_exports": @(count), @"selection": @"exclusive-process-window-set",
                 @"product_acceptance_verified": @NO};
    } @catch (NSException *error) {
        return @{@"available": @NO, @"error": error.reason ?: @"Output preflight failed."};
    }
}

static BOOL sourceExclusive(CGWindowID expected) {
    // Role-only observations have no carrier and cannot establish source ownership.
    if (expected == 0) return NO;
    int count = proc_listallpids(NULL, 0);
    if (count <= 0) return NO;
    int capacity = count + 128;
    pid_t *pids = calloc((size_t)capacity, sizeof(pid_t));
    if (!pids) return NO;
    int actual = proc_listallpids(pids, capacity * (int)sizeof(pid_t));
    BOOL exclusive = actual > 0 && actual < capacity;
    NSUInteger matches = 0;
    for (int i = 0; i < actual && i < capacity; i++) {
        char name[PROC_PIDPATHINFO_MAXSIZE] = {0};
        if (proc_name(pids[i], name, sizeof(name)) <= 0) continue;
        if (!strcmp(name, rendererName)) { matches++; if (pids[i] != getpid()) exclusive = NO; }
    }
    free(pids);
    if (!exclusive || matches != 1) return NO;
    CFArrayRef raw = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
    if (!raw) return NO;
    NSArray *windows = (__bridge NSArray *)raw;
    NSUInteger owned = 0;
    BOOL valid = YES;
    for (NSDictionary *window in windows) {
        pid_t pid = [window[(id)kCGWindowOwnerPID] intValue];
        NSString *name = window[(id)kCGWindowOwnerName];
        if ([name isEqual:@(rendererWindowOwner)] && pid != getpid()) { valid = NO; break; }
        if (pid == getpid()) {
            owned++;
            if ([window[(id)kCGWindowNumber] unsignedIntValue] != expected ||
                ![name isEqual:@(rendererWindowOwner)]) { valid = NO; break; }
        }
    }
    CFRelease(raw);
    return valid && owned == 1;
}

BOOL ScreenQuickSplitOutputSourceExclusive(CGWindowID window) { return sourceExclusive(window); }

NSDictionary *ScreenQuickSplitOutputDisplayRole(CGDirectDisplayID display) {
    if (!verified || !display) return @{};
    @try {
        id mgr = manager();
        if ([mgr respondsToSelector:@selector(displays)]) {
            for (id item in [mgr displays]) {
                if ([item respondsToSelector:@selector(displayID)] && [item displayID] == display &&
                    [item respondsToSelector:@selector(isTV)]) return @{@"eligible": @([item isTV])};
            }
        }
    } @catch (NSException *error) { return @{}; }
    return @{};
}

NSDictionary *ScreenQuickSplitOutputObserve(CGDirectDisplayID display, uint32_t serial, CGWindowID window) {
    if (!verified) return @{@"known": @NO};
    @try {
        BOOL identity = display != 0 && serial != 0 && CGDisplaySerialNumber(display) == serial;
        id mgr = manager();
        id independent = NSNull.null, tv = NSNull.null;
        if ([mgr respondsToSelector:@selector(independentOutputDisplays)]) {
            NSArray *outputs = [mgr independentOutputDisplays];
            if ([outputs isKindOfClass:NSArray.class]) {
                BOOL found = NO, complete = YES;
                for (id item in outputs) {
                    if (![item respondsToSelector:@selector(displayID)]) { complete = NO; break; }
                    if ([item displayID] == display) found = YES;
                }
                if (complete) independent = @(found);
            }
        }
        if ([mgr respondsToSelector:@selector(displays)]) {
            for (id item in [mgr displays]) {
                if ([item respondsToSelector:@selector(displayID)] && [item displayID] == display &&
                    [item respondsToSelector:@selector(isTV)]) tv = @([item isTV]);
            }
        }
        BOOL desktop = NO;
        for (NSScreen *screen in NSScreen.screens)
            if ([screen.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == display) desktop = YES;
        return @{@"known": @YES, @"identity_matches": @(identity),
                 @"source_exclusive": @(sourceExclusive(window)), @"independent": independent,
                 @"presentation": @(((IsPresent)dlsym(sky, "SLSIsPresentationDisplay"))(display)),
                 @"desktop": @(desktop), @"tv": tv};
    } @catch (NSException *error) { return @{@"known": @NO}; }
}

int32_t ScreenQuickSplitOutputSetIndependent(CGDirectDisplayID display, BOOL enabled) {
    if (!verified || !display) return -1;
    void *config = NULL;
    int32_t status = ((Begin)dlsym(sky, "SLSBeginDisplayConfiguration"))(&config);
    if (status || !config) return status ?: -1;
    status = ((Independent)dlsym(sky, "SLSConfigureDisplayIndependentOutput"))(config, display, enabled);
    if (status) { ((Cancel)dlsym(sky, "SLSCancelDisplayConfiguration"))(config); return status; }
    return ((Complete)dlsym(sky, "SLSCompleteDisplayConfigurationWithOption"))(config, 1);
}

BOOL ScreenQuickSplitOutputSelectOwnProcess(CGDirectDisplayID display, BOOL enabled) {
    if (!verified || !display) return NO;
    int32_t connection = ((Connection)dlsym(sky, "SLSMainConnectionID"))();
    if (!connection) return NO;
    ((AppName)dlsym(sky, "SLSSetPresentationDisplayApp"))(connection, display, enabled ? rendererWindowOwner : "");
    return YES; // Only confirms submission of a void-like call, not its effect.
}

int32_t ScreenQuickSplitOutputSetPresentation(CGDirectDisplayID display, BOOL enabled) {
    if (!verified || !display) return -1;
    int32_t connection = ((Connection)dlsym(sky, "SLSMainConnectionID"))();
    if (!connection) return -1;
    return ((Present)dlsym(sky, "SLSSetPresentationDisplay"))(connection, display, enabled);
}
