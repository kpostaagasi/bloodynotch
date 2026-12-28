// How far the lid is open, in degrees, from the sensor in the hinge. MacBooks with Apple silicon have
// one, except the first Air and the 13-inch Pro. Left alone it reports about once a second, too
// rarely for a quick dip, so this asks: now and then while the lid rests, often while it moves.

#import "nt.h"
#import <IOKit/hid/IOHIDManager.h>

/// Milliseconds between two questions at rest and on the move. Each takes about half of one.
static const uint64_t REST_MS = 150, MOVE_MS = 16;
/// The lid counts as standing still after this many seconds without a new angle.
static const CFTimeInterval STILL = 0.24;

/// The sensor and what is known about it. Everything here happens on one queue of its own.
@interface NTHinge : NSObject
@property (nonatomic, assign) IOHIDManagerRef manager;
@property (nonatomic, assign) IOHIDDeviceRef device;   // kept alive by the manager
@property (nonatomic, strong) dispatch_source_t timer;
@property (nonatomic, assign) int angle;
@property (nonatomic, assign) CFTimeInterval changed;
@property (nonatomic, assign) BOOL moving;
@end

static NTHinge *g_hinge;   // the one in use; main thread only

static dispatch_queue_t hinge_queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("bloodynotch.lid", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0)); });
    return q;
}

/// Degrees, or -1 when the sensor does not answer.
static int ask(IOHIDDeviceRef device) {
    uint8_t bytes[8] = { 0 };
    CFIndex len = sizeof bytes;
    if (IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, bytes, &len) != kIOReturnSuccess || len < 3) return -1;
    int angle = bytes[1] | bytes[2] << 8;
    return angle <= 360 ? angle : -1;
}

@implementation NTHinge

- (BOOL)find {
    self.manager = IOHIDManagerCreate(kCFAllocatorDefault, kIOHIDOptionsTypeNone);
    IOHIDManagerSetDeviceMatching(self.manager, (__bridge CFDictionaryRef)@{ @kIOHIDVendorIDKey : @0x05AC, @kIOHIDPrimaryUsagePageKey : @0x20, @kIOHIDPrimaryUsageKey : @0x8A });
    IOHIDManagerOpen(self.manager, kIOHIDOptionsTypeNone);
    NSSet *found = CFBridgingRelease(IOHIDManagerCopyDevices(self.manager));
    for (id one in found) {
        IOHIDDeviceRef d = (__bridge IOHIDDeviceRef)one;
        if (IOHIDDeviceOpen(d, kIOHIDOptionsTypeNone) != kIOReturnSuccess) continue;
        // Some of these devices only pretend: they open and never answer.
        self.angle = ask(d);
        if (self.angle >= 0) { self.device = d; return YES; }
        IOHIDDeviceClose(d, kIOHIDOptionsTypeNone);
    }
    return NO;
}

- (void)askEvery:(uint64_t)ms {
    dispatch_source_set_timer(self.timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ms * NSEC_PER_MSEC)), ms * NSEC_PER_MSEC, ms * NSEC_PER_MSEC / 8);
}

- (void)say:(NSString *)event {
    // The moment goes along, because the app may be busy when it hears of it.
    NSString *text = [NSString stringWithFormat:@"%@:[%d,%lld]", event, self.angle, (long long)(NSDate.date.timeIntervalSince1970 * 1000)];
    // Nobody wants to hear from a sensor that has been switched off meanwhile.
    dispatch_async(dispatch_get_main_queue(), ^{ if (g_hinge == self) push_event(text); });
}

- (void)look {
    int angle = ask(self.device);
    CFTimeInterval now = CFAbsoluteTimeGetCurrent();
    // One degree up or down is only a shaking desk.
    if (angle >= 0 && abs(angle - self.angle) > 1) {
        self.angle = angle;
        self.changed = now;
        if (!self.moving) { self.moving = YES; [self askEvery:MOVE_MS]; }
        [self say:@"lid"];
    } else if (self.moving && now - self.changed > STILL) {
        self.moving = NO;
        [self askEvery:REST_MS];
        [self say:@"lidstill"];
    }
}

- (void)start {
    if (![self find]) return;
    [self say:@"lidhere"];
    self.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, hinge_queue());
    [self askEvery:REST_MS];
    __weak NTHinge *me = self;
    dispatch_source_set_event_handler(self.timer, ^{ @autoreleasepool { [me look]; } });
    dispatch_resume(self.timer);
}

- (void)stop {
    if (self.timer) dispatch_source_cancel(self.timer);
    self.timer = nil;
    if (self.device) IOHIDDeviceClose(self.device, kIOHIDOptionsTypeNone);
    self.device = NULL;
    if (!self.manager) return;
    IOHIDManagerClose(self.manager, kIOHIDOptionsTypeNone);
    CFRelease(self.manager);
    self.manager = NULL;
}

@end

void lid_run(BOOL on) {
    if (on == (g_hinge != nil)) return;
    NTHinge *hinge = on ? [[NTHinge alloc] init] : g_hinge;
    g_hinge = on ? hinge : nil;
    dispatch_async(hinge_queue(), ^{ if (on) [hinge start]; else [hinge stop]; });
}
