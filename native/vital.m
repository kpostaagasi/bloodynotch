// Apps that have stopped answering, and the shock that brings them back.

#import "nt.h"
#import <ApplicationServices/ApplicationServices.h>

/// Seconds between two questions, how long one waits for its answer, and how long an app may owe one
/// before it counts as frozen. macOS itself takes about eighteen.
static const double ASK_EVERY = 2, DEADLINE = 0.5, PATIENCE = 8;
/// A program that has just been opened is busy with itself.
static const double NEWBORN = 20;

static dispatch_source_t g_timer;
static dispatch_queue_t g_nurse;                                   // a question can block, so it is asked from here
static NSMutableDictionary<NSNumber *, NSNumber *> *g_heard;       // process -> when it answered last, in Unix ms
static pid_t g_patient;
static BOOL g_asking;

static long long ms_now(void) { return (long long)(NSDate.date.timeIntervalSince1970 * 1000); }

/// Asks for the window in front, which every app knows and which costs it nothing.
static BOOL answers(pid_t pid) {
    AXUIElementRef app = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(app, DEADLINE);
    CFTypeRef v = NULL;
    AXError e = AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute, &v);
    if (v) CFRelease(v);
    CFRelease(app);
    return e != kAXErrorCannotComplete;
}

static void hear(pid_t pid, BOOL answered) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (!g_timer || !app) return;
    if (answered) {
        g_heard[@(pid)] = @(ms_now());
        if (pid == g_patient) { g_patient = 0; push_event([NSString stringWithFormat:@"woke:%d", pid]); }
        return;
    }
    // Some programs never answer anybody. Only one that used to can fall silent.
    NSNumber *last = g_heard[@(pid)];
    if (!last || ms_now() - last.longLongValue < PATIENCE * 1000) return;
    g_patient = pid;
    push_event([@"silent:" stringByAppendingString:json_text(@{ @"pid" : @(pid), @"app" : app.localizedName ?: @"", @"path" : app.bundleURL.path ?: @"", @"since" : last })]);
}

static void make_rounds(void) {
    static long long last;
    long long now = ms_now();
    // The Mac slept: nobody owes an answer for that time.
    if (last && now - last > 3 * ASK_EVERY * 1000) for (NSNumber *pid in g_heard.allKeys) g_heard[pid] = @(now);
    last = now;
    if (g_asking || !AXIsProcessTrusted()) return;
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    BOOL grown = front.launchDate ? -front.launchDate.timeIntervalSinceNow > NEWBORN : YES;
    pid_t one = front && grown && front.activationPolicy == NSApplicationActivationPolicyRegular && front.processIdentifier != getpid() ? front.processIdentifier : 0;
    pid_t other = g_patient != one ? g_patient : 0;
    if (!one && !other) return;
    g_asking = YES;
    dispatch_async(g_nurse, ^{
        BOOL a = one ? answers(one) : YES, b = other ? answers(other) : YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            g_asking = NO;
            if (one) hear(one, a);
            if (other) hear(other, b);
        });
    });
}

void vital_run(BOOL on) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_nurse = dispatch_queue_create("bloodynotch.nurse", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        g_heard = [NSMutableDictionary dictionary];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidTerminateApplicationNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            pid_t pid = [n.userInfo[NSWorkspaceApplicationKey] processIdentifier];
            [g_heard removeObjectForKey:@(pid)];
            if (pid != g_patient || !pid) return;
            g_patient = 0;
            push_event([NSString stringWithFormat:@"ended:%d", pid]);
        }];
    });
    if (on == (g_timer != nil)) return;
    if (!on) { dispatch_source_cancel(g_timer); g_timer = nil; g_patient = 0; return; }
    g_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(g_timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), (uint64_t)(ASK_EVERY * NSEC_PER_SEC), 200 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(g_timer, ^{ @autoreleasepool { make_rounds(); look_for_pointer(); } });
    dispatch_resume(g_timer);
}

// ---------------------------------------------------------------- the shock

/// Waits up to forty seconds for the first answer of an app that was just opened.
static void feel_for_pulse(pid_t pid) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL alive = NO;
        for (int i = 0; i < 80 && !alive && kill(pid, 0) == 0; i++) { if (!(alive = answers(pid))) usleep(300000); }
        dispatch_async(dispatch_get_main_queue(), ^{ push_event(alive ? [NSString stringWithFormat:@"alive:%d", pid] : @"lost"); });
    });
}

static void open_again(NSRunningApplication *app, NSURL *where, int tries) {
    BOOL runs = app && !app.terminated;
    if (runs && tries < 60) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ open_again(app, where, tries + 1); });
        return;
    }
    // Asked for an app that is not there any more, macOS would put up a dialog of its own.
    if (runs || ![where checkResourceIsReachableAndReturnError:nil]) { push_event(@"lost"); return; }
    NSWorkspaceOpenConfiguration *c = [NSWorkspaceOpenConfiguration configuration];
    c.activates = YES;
    [NSWorkspace.sharedWorkspace openApplicationAtURL:where configuration:c completionHandler:^(NSRunningApplication *a, NSError *e) {
        (void)e;
        pid_t pid = a.processIdentifier;
        dispatch_async(dispatch_get_main_queue(), ^{ if (a && pid > 0) feel_for_pulse(pid); else push_event(@"lost"); });
    }];
}

/// Quits the app without asking it, since it does not answer, and opens it again. Sends `alive:<pid>`
/// or `lost`. An app that is gone already is only opened.
void vital_shock(pid_t pid, NSString *path) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    NSURL *where = app.bundleURL ?: (path.length ? [NSURL fileURLWithPath:path] : nil);
    if (pid == g_patient) g_patient = 0;
    if (!where) { push_event(@"lost"); return; }
    [app forceTerminate];
    open_again(app, where, app ? 0 : 60);
}
