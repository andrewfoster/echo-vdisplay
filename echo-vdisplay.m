// echo-vdisplay.m
// Keeps a lid-closed MacBook awake on AC power and attaches a virtual Retina
// display while the lid is closed so Echo can unlock and stream it.
//
// Build:
//   clang -O2 -fobjc-arc -Wall -Wextra echo-vdisplay.m -o echo-vdisplay \
//     -framework Foundation -framework CoreGraphics -framework IOKit
//
// Usage:
//   ./echo-vdisplay                 # 1920x1080 HiDPI, active only while lid is closed on AC
//   ./echo-vdisplay 1440 900        # custom logical resolution (2x Retina)
//   ./echo-vdisplay --always        # keep the virtual display attached even with lid open

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

@protocol VDDescriptor <NSObject>
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSString *name;
@property (nonatomic, assign) uint32_t maxPixelsWide;
@property (nonatomic, assign) uint32_t maxPixelsHigh;
@property (nonatomic, assign) CGSize sizeInMillimeters;
@property (nonatomic, assign) uint32_t productID;
@property (nonatomic, assign) uint32_t vendorID;
@property (nonatomic, assign) uint32_t serialNum;
@property (nonatomic, assign) CGPoint redPrimary;
@property (nonatomic, assign) CGPoint greenPrimary;
@property (nonatomic, assign) CGPoint bluePrimary;
@property (nonatomic, assign) CGPoint whitePoint;
@end

@protocol VDMode <NSObject>
- (instancetype)initWithWidth:(uint32_t)width height:(uint32_t)height refreshRate:(double)refreshRate;
@end

@protocol VDSettings <NSObject>
@property (nonatomic, strong) NSArray *modes;
@property (nonatomic, assign) uint32_t hiDPI;
@end

@protocol VDDisplay <NSObject>
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@property (nonatomic, readonly) CGDirectDisplayID displayID;
@end

static id<VDDisplay> gDisplay = nil;
static IOPMAssertionID gSleepAssertion = kIOPMNullAssertionID;
static uint32_t gWidth = 1920;
static uint32_t gHeight = 1080;
static BOOL gAlwaysOn = NO;

static BOOL isLidClosed(void) {
    io_service_t root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (root == IO_OBJECT_NULL) return NO;
    CFTypeRef val = IORegistryEntryCreateCFProperty(root, CFSTR("AppleClamshellState"), kCFAllocatorDefault, 0);
    IOObjectRelease(root);
    BOOL closed = (val && CFGetTypeID(val) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)val));
    if (val) CFRelease(val);
    return closed;
}

static BOOL isOnACPower(void) {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (!info) return NO;
    CFStringRef type = IOPSGetProvidingPowerSourceType(info);
    BOOL onAC = (type && CFEqual(type, CFSTR(kIOPMACPowerKey)));
    CFRelease(info);
    return onAC;
}

static BOOL hasOtherExternalDisplay(CGDirectDisplayID ignoreID) {
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(0, NULL, &count) != kCGErrorSuccess || count == 0) return NO;
    CGDirectDisplayID *list = calloc(count, sizeof(CGDirectDisplayID));
    if (!list) return NO;
    BOOL found = NO;
    if (CGGetOnlineDisplayList(count, list, &count) == kCGErrorSuccess) {
        for (uint32_t i = 0; i < count; i++) {
            if (list[i] != ignoreID && CGDisplayIsBuiltin(list[i]) == 0) {
                found = YES;
                break;
            }
        }
    }
    free(list);
    return found;
}

static void wakeDisplayBriefly(void) {
    IOPMAssertionID wakeID = kIOPMNullAssertionID;
    if (IOPMAssertionDeclareUserActivity(CFSTR("echo-vdisplay hotplug"), kIOPMUserActiveLocal, &wakeID) == kIOReturnSuccess) {
        IOPMAssertionRelease(wakeID);
    }
}

static void createVirtualDisplay(void) {
    if (gDisplay) return;
    Class descClass = NSClassFromString(@"CGVirtualDisplayDescriptor");
    Class dispClass = NSClassFromString(@"CGVirtualDisplay");
    Class settingsClass = NSClassFromString(@"CGVirtualDisplaySettings");
    Class modeClass = NSClassFromString(@"CGVirtualDisplayMode");
    if (!descClass || !dispClass || !settingsClass || !modeClass) {
        fprintf(stderr, "error: CGVirtualDisplay private classes unavailable on this macOS version\n");
        return;
    }

    wakeDisplayBriefly();

    id<VDDescriptor> desc = (id<VDDescriptor>)[[descClass alloc] init];
    desc.queue = dispatch_get_main_queue();
    desc.name = @"Echo Virtual Display";
    desc.maxPixelsWide = gWidth * 2;
    desc.maxPixelsHigh = gHeight * 2;
    desc.sizeInMillimeters = CGSizeMake(gWidth * 2 * 25.4 / 220.0, gHeight * 2 * 25.4 / 220.0);
    desc.vendorID = 0xEC00;
    desc.productID = 0x0001;
    desc.serialNum = 1;
    // Standard sRGB primaries + D65 white point
    desc.redPrimary   = CGPointMake(0.6400, 0.3300);
    desc.greenPrimary = CGPointMake(0.3000, 0.6000);
    desc.bluePrimary  = CGPointMake(0.1500, 0.0600);
    desc.whitePoint   = CGPointMake(0.3127, 0.3290);

    id<VDDisplay> disp = [(id<VDDisplay>)[dispClass alloc] initWithDescriptor:desc];
    if (!disp) {
        fprintf(stderr, "error: failed to create CGVirtualDisplay\n");
        return;
    }

    id<VDSettings> settings = (id<VDSettings>)[[settingsClass alloc] init];
    settings.hiDPI = 1;
    settings.modes = @[
        [(id<VDMode>)[modeClass alloc] initWithWidth:gWidth * 2 height:gHeight * 2 refreshRate:60.0],
        [(id<VDMode>)[modeClass alloc] initWithWidth:gWidth     height:gHeight     refreshRate:60.0],
    ];
    if (![disp applySettings:settings]) {
        fprintf(stderr, "error: failed to apply display settings\n");
        return;
    }

    gDisplay = disp;
    printf("[echo-vdisplay] attached virtual display (id=%u, %ux%u @2x)\n",
           disp.displayID, gWidth, gHeight);
    fflush(stdout);
}

static void destroyVirtualDisplay(void) {
    if (!gDisplay) return;
    CGDirectDisplayID oldID = gDisplay.displayID;
    wakeDisplayBriefly();
    gDisplay = nil;
    printf("[echo-vdisplay] detached virtual display (id=%u)\n", oldID);
    fflush(stdout);
}

static void reconcile(void) {
    BOOL wantDisplay = gAlwaysOn || (isLidClosed() && isOnACPower() && !hasOtherExternalDisplay(gDisplay ? gDisplay.displayID : 0));
    if (wantDisplay) {
        createVirtualDisplay();
    } else {
        destroyVirtualDisplay();
    }
}

static void pmCallback(void *refcon, io_service_t service, natural_t msgType, void *msgArg) {
    (void)refcon; (void)service; (void)msgType; (void)msgArg;
    reconcile();
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        int positional = 0;
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--always") == 0) {
                gAlwaysOn = YES;
            } else if (positional == 0) {
                gWidth = (uint32_t)atoi(argv[i]);
                positional++;
            } else if (positional == 1) {
                gHeight = (uint32_t)atoi(argv[i]);
                positional++;
            }
        }
        if (gWidth < 640 || gHeight < 480) {
            fprintf(stderr, "error: invalid resolution %ux%u\n", gWidth, gHeight);
            return 1;
        }

        // Prevent clamshell sleep while on AC power (macOS ignores this on battery).
        IOReturn r = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventSystemSleep,
            kIOPMAssertionLevelOn,
            CFSTR("echo-vdisplay: keep awake on AC power with lid closed"),
            &gSleepAssertion
        );
        if (r != kIOReturnSuccess) {
            fprintf(stderr, "warning: PreventSystemSleep assertion failed (0x%x)\n", r);
        }

        // Watch IOPMrootDomain for lid open/close and power-source changes.
        IONotificationPortRef port = IONotificationPortCreate(kIOMainPortDefault);
        io_object_t notifier = IO_OBJECT_NULL;
        io_service_t root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
        if (port && root != IO_OBJECT_NULL) {
            IONotificationPortSetDispatchQueue(port, dispatch_get_main_queue());
            IOServiceAddInterestNotification(port, root, kIOGeneralInterest, pmCallback, NULL, &notifier);
        }
        if (root != IO_OBJECT_NULL) IOObjectRelease(root);

        // Clean shutdown on Ctrl+C / SIGTERM so the virtual display is removed cleanly.
        signal(SIGINT, SIG_IGN);
        signal(SIGTERM, SIG_IGN);
        void (^shutdownBlock)(void) = ^{
            destroyVirtualDisplay();
            if (gSleepAssertion != kIOPMNullAssertionID) {
                IOPMAssertionRelease(gSleepAssertion);
                gSleepAssertion = kIOPMNullAssertionID;
            }
            if (notifier != IO_OBJECT_NULL) IOObjectRelease(notifier);
            if (port) IONotificationPortDestroy(port);
            exit(0);
        };
        dispatch_source_t sigInt = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0, dispatch_get_main_queue());
        dispatch_source_t sigTerm = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(sigInt, shutdownBlock);
        dispatch_source_set_event_handler(sigTerm, shutdownBlock);
        dispatch_resume(sigInt);
        dispatch_resume(sigTerm);

        printf("[echo-vdisplay] watching lid (AC power, %ux%u @2x%s). Ctrl+C to quit.\n",
               gWidth, gHeight, gAlwaysOn ? ", always-on" : "");
        fflush(stdout);

        reconcile();
        dispatch_main();
    }
    return 0;
}
