// Who drinks the battery, how hot the Mac is, and the tone of a flat line.

#import "nt.h"
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <libproc.h>

static dispatch_source_t g_sips;
static NSMutableDictionary<NSNumber *, NSNumber *> *g_before;   // process -> energy it had used
static NSMutableDictionary<NSNumber *, NSNumber *> *g_watts;    // app -> watts, smoothed
static CFAbsoluteTime g_before_at;

static dispatch_queue_t sip_queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("bloodynotch.drain", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0)); });
    return q;
}

/// What the whole Mac draws in watts and what the battery holds in watt-hours, as far as it says.
static void battery(double *load, double *charge) {
    *load = *charge = 0;
    io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (!s) return;
    CFMutableDictionaryRef raw = NULL;
    if (IORegistryEntryCreateCFProperties(s, &raw, kCFAllocatorDefault, 0) == KERN_SUCCESS && raw) {
        NSDictionary *d = CFBridgingRelease(raw), *t = d[@"PowerTelemetryData"];
        double volts = [d[@"Voltage"] doubleValue] / 1000;
        *charge = [d[@"AppleRawCurrentCapacity"] doubleValue] / 1000 * volts;
        if ([t isKindOfClass:NSDictionary.class]) *load = [t[@"SystemLoad"] doubleValue] / 1000;
        // Older Macs leave the load out; on battery the current out of it says the same.
        if (*load <= 0) *load = fabs((double)[d[@"InstantAmperage"] longLongValue]) / 1000 * volts;
    }
    IOObjectRelease(s);
}

/// One sweep over all processes. Adds up what each app and its helpers used since the last one.
static void sip(void) {
    static pid_t (*responsible)(pid_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ responsible = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid"); });
    pid_t pids[8192];
    int n = proc_listpids(PROC_UID_ONLY, getuid(), pids, sizeof pids) / (int)sizeof *pids;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double seconds = now - g_before_at;
    NSMutableDictionary *used = [NSMutableDictionary dictionary], *fresh = [NSMutableDictionary dictionary];
    for (int i = 0; i < n; i++) {
        struct rusage_info_v6 u;
        if (pids[i] <= 0 || proc_pid_rusage(pids[i], RUSAGE_INFO_V6, (rusage_info_t *)&u) != 0) continue;
        used[@(pids[i])] = @(u.ri_energy_nj);
        NSNumber *had = g_before[@(pids[i])];
        if (!had || u.ri_energy_nj <= had.unsignedLongLongValue) continue;
        NSNumber *owner = @(responsible ? responsible(pids[i]) : pids[i]);
        fresh[owner] = @([fresh[owner] doubleValue] + (double)(u.ri_energy_nj - had.unsignedLongLongValue) / 1e9 / seconds);
    }
    BOOL first = g_before == nil;
    g_before = used;
    g_before_at = now;
    if (first) return;
    NSMutableDictionary *next = [NSMutableDictionary dictionary];
    for (NSNumber *owner in [NSSet setWithArray:[g_watts.allKeys ?: @[] arrayByAddingObjectsFromArray:fresh.allKeys]]) {
        double w = [fresh[owner] doubleValue];
        next[owner] = @(g_watts[owner] ? 0.55 * g_watts[owner].doubleValue + 0.45 * w : w);
    }
    g_watts = next;
    NSMutableArray *apps = [NSMutableArray array];
    for (NSNumber *owner in [next keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) { return [b compare:a]; }]) {
        if (apps.count == 6) break;
        NSRunningApplication *a = [NSRunningApplication runningApplicationWithProcessIdentifier:owner.intValue];
        // Finder and the like come straight back, so a stake is wasted on them.
        if (!a.bundleURL || a.terminated || [a.bundleURL.path hasPrefix:@"/System/Library/"]) continue;
        [apps addObject:@{ @"pid" : owner, @"app" : a.localizedName ?: @"", @"path" : a.bundleURL.path, @"watts" : next[owner] }];
    }
    double load, charge;
    battery(&load, &charge);
    NSString *j = json_text(@{ @"load" : @(load), @"charge" : @(charge), @"apps" : apps });
    dispatch_async(dispatch_get_main_queue(), ^{ if (g_sips) push_event([@"drain:" stringByAppendingString:j]); });
}

void drain_run(BOOL on) {
    if (on == (g_sips != nil)) return;
    if (!on) {
        dispatch_source_cancel(g_sips);
        g_sips = nil;
        return;
    }
    g_sips = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, sip_queue());
    dispatch_source_set_timer(g_sips, dispatch_time(DISPATCH_TIME_NOW, 900 * NSEC_PER_MSEC), 1500 * NSEC_PER_MSEC, 100 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(g_sips, ^{ @autoreleasepool { sip(); } });
    dispatch_async(sip_queue(), ^{ g_before = nil; g_watts = nil; @autoreleasepool { sip(); } });
    dispatch_resume(g_sips);
}

void drain_stake(pid_t pid) { [[NSRunningApplication runningApplicationWithProcessIdentifier:pid] terminate]; }

// ---------------------------------------------------------------- heat

void heat_watch(void) {
    void (^tell)(NSNotification *) = ^(NSNotification *n) {
        (void)n;
        push_event([NSString stringWithFormat:@"heat:%ld", (long)NSProcessInfo.processInfo.thermalState]);
    };
    [NSNotificationCenter.defaultCenter addObserverForName:NSProcessInfoThermalStateDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:tell];
    if (NSProcessInfo.processInfo.thermalState != NSProcessInfoThermalStateNominal) tell(nil);
}

/// Where something falling at two places would land. The question is [x, x, from, to]; the answer is
/// `floor:[y,y]`, the top edge of the first window whose edge is in sight there, or 0.
void find_floors(NSArray<NSNumber *> *question) {
    if (question.count != 4) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
        double from = question[2].doubleValue, to = question[3].doubleValue;
        int floors[2] = { 0, 0 };
        for (int side = 0; side < 2; side++) {
            double x = question[side].doubleValue;
            NSMutableArray<NSValue *> *before = [NSMutableArray array];   // windows further in front
            for (NSDictionary *w in list) {
                CGRect r;
                if ([w[(id)kCGWindowLayer] intValue] != 0 || [w[(id)kCGWindowAlpha] doubleValue] < 0.05) continue;
                if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r)) continue;
                // A puddle needs some room, and rounded corners hold none.
                if (x < CGRectGetMinX(r) + 18 || x > CGRectGetMaxX(r) - 18 || r.size.height < 50) continue;
                double y = r.origin.y;
                BOOL hidden = y < from || y > to || (floors[side] && y >= floors[side]);
                for (NSValue *v in before) if (NSPointInRect(NSMakePoint(x, y), v.rectValue)) hidden = YES;
                if (!hidden) floors[side] = (int)y;
                [before addObject:[NSValue valueWithRect:r]];
            }
        }
        push_event([NSString stringWithFormat:@"floor:[%d,%d]", floors[0], floors[1]]);
    });
}

// ---------------------------------------------------------------- flat line

/// The long beep of a heart monitor, quiet and with soft ends.
void flat_tone(void) {
    static NSSound *sound;
    if (!sound) {
        const uint32_t rate = 22050, frames = rate * 11 / 10;
        NSMutableData *wav = [NSMutableData dataWithLength:44 + frames * 2];
        uint8_t *b = wav.mutableBytes;
        uint32_t riff = 36 + frames * 2, sixteen = 16, bytes = rate * 2, data = frames * 2;
        uint16_t one = 1, two = 2, bits = 16;
        memcpy(b, "RIFF", 4); memcpy(b + 4, &riff, 4); memcpy(b + 8, "WAVEfmt ", 8); memcpy(b + 16, &sixteen, 4);
        memcpy(b + 20, &one, 2); memcpy(b + 22, &one, 2); memcpy(b + 24, &rate, 4); memcpy(b + 28, &bytes, 4);
        memcpy(b + 32, &two, 2); memcpy(b + 34, &bits, 2); memcpy(b + 36, "data", 4); memcpy(b + 40, &data, 4);
        int16_t *s = (int16_t *)(void *)(b + 44);
        for (uint32_t i = 0; i < frames; i++) {
            double t = (double)i / rate, end = 1.1 - t;
            s[i] = (int16_t)(9000 * sin(2 * M_PI * 988 * t) * MIN(1, t / 0.012) * MIN(1, end / 0.22));
        }
        sound = [[NSSound alloc] initWithData:wav];
        sound.volume = 0.5;
    }
    [sound stop];
    [sound play];
}
