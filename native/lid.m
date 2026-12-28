// How far the lid is open, in degrees, from the sensor in the hinge. MacBooks with Apple silicon have
// one, except the first Air and the 13-inch Pro. It speaks up whenever the lid moves, so nobody has
// to keep asking.

#import "nt.h"
#import <IOKit/hid/IOHIDManager.h>

/// The lid counts as standing still after this long without a new angle.
static const int64_t STILL_MS = 240;

static IOHIDManagerRef g_manager;
static IOHIDDeviceRef g_hinge;
static uint8_t g_report[16];
static int g_angle = -1;
static unsigned g_turn;

static void take(int angle) {
    if (angle < 0 || angle > 360 || angle == g_angle) return;
    BOOL first = g_angle < 0;
    g_angle = angle;
    push_event([NSString stringWithFormat:first ? @"lidhere:%d" : @"lid:%d", angle]);
    if (first) return;
    unsigned turn = ++g_turn;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, STILL_MS * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (turn == g_turn && g_manager) push_event([NSString stringWithFormat:@"lidstill:%d", angle]);
    });
}

static void on_report(void *ctx, IOReturn result, void *sender, IOHIDReportType type, uint32_t number, uint8_t *bytes, CFIndex len) {
    (void)ctx; (void)sender; (void)type;
    if (result == kIOReturnSuccess && number == 1 && len >= 3) take(bytes[1] | bytes[2] << 8);
}

void lid_run(BOOL on) {
    if (on == (g_manager != NULL)) return;
    if (!on) {
        if (g_hinge) {
            IOHIDDeviceUnscheduleFromRunLoop(g_hinge, CFRunLoopGetMain(), kCFRunLoopCommonModes);
            IOHIDDeviceClose(g_hinge, kIOHIDOptionsTypeNone);
            g_hinge = NULL;
        }
        IOHIDManagerClose(g_manager, kIOHIDOptionsTypeNone);
        CFRelease(g_manager);
        g_manager = NULL;
        g_angle = -1;
        return;
    }
    g_manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(g_manager, (__bridge CFDictionaryRef)@{ @kIOHIDVendorIDKey : @0x05AC, @kIOHIDPrimaryUsagePageKey : @0x20, @kIOHIDPrimaryUsageKey : @0x8A });
    IOHIDManagerOpen(g_manager, kIOHIDOptionsTypeNone);
    NSSet *found = CFBridgingRelease(IOHIDManagerCopyDevices(g_manager));
    for (id one in found) {
        IOHIDDeviceRef d = (__bridge IOHIDDeviceRef)one;
        uint8_t bytes[8] = { 0 };
        CFIndex len = sizeof bytes;
        if (IOHIDDeviceOpen(d, kIOHIDOptionsTypeNone) != kIOReturnSuccess) continue;
        // Some of these devices only pretend: they open and never answer.
        if (IOHIDDeviceGetReport(d, kIOHIDReportTypeFeature, 1, bytes, &len) != kIOReturnSuccess || len < 3) { IOHIDDeviceClose(d, kIOHIDOptionsTypeNone); continue; }
        g_hinge = d;   // the manager keeps it alive
        IOHIDDeviceRegisterInputReportCallback(d, g_report, sizeof g_report, on_report, NULL);
        IOHIDDeviceScheduleWithRunLoop(d, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        take(bytes[1] | bytes[2] << 8);
        break;
    }
}
