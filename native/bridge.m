// macOS bridge for BloodyNotch: everything Blood cannot reach by itself.
// This file holds other apps' windows (Accessibility), window snapshots (ScreenCaptureKit), global
// keys, the pointer over the notch, and the full-screen overlay that plays the mesh animation Blood
// computes. Its neighbours: media.m, sound.m, day.m, shelf.m, mirror.m, lid.m, drain.m, vital.m and
// hand.m; pulse.m, steps.m, herdr.m, hermes.m and field.m are about agents.
//
// Threading: every exported function runs on the main thread, which is also Blood's UI thread.
// Events travel to Blood through a queue plus one byte on a pipe that Blood's runner watches.

#import "nt.h"
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <CoreServices/CoreServices.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <ServiceManagement/ServiceManagement.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <objc/runtime.h>
#include <unistd.h>

// Private but long-stable: maps an Accessibility window to its window-server id.
extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *out);

// ---------------------------------------------------------------- event queue

static int g_pipe[2] = { -1, -1 };
static NSMutableArray<NSString *> *g_events;

void push_event(NSString *event) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ push_event(event); });
        return;
    }
    [g_events addObject:event];
    const uint8_t one = 1;
    (void)!write(g_pipe[1], &one, 1);
}

static uint64_t copy_out(NSString *text, uint8_t *out, size_t cap) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data || data.length > cap) return 0;
    memcpy(out, data.bytes, data.length);
    return data.length;
}

static NSString *text_in(const uint8_t *bytes, size_t len) {
    NSString *s = [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
    return s ?: @"";
}

NSString *json_text(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
}

/// Moves the next queued event into `out`. Returns its length, 0 when the queue is empty.
uint64_t nt_next_event(uint8_t *out, size_t cap) {
    uint8_t drain[64];
    while (read(g_pipe[0], drain, sizeof drain) > 0) {}
    if (g_events.count == 0) return 0;
    NSString *event = g_events.firstObject;
    [g_events removeObjectAtIndex:0];
    uint64_t n = copy_out(event, out, cap);
    return n > 0 ? n : copy_out(@"?", out, cap);
}

// ---------------------------------------------------------------- geometry

/// The screen the notch lives on: the one under the pointer, so the notch follows the user
/// across displays. Falls back to a notched screen, then the main one.
NSScreen *notch_screen(void) {
    NSPoint m = NSEvent.mouseLocation;
    for (NSScreen *s in NSScreen.screens) if (NSPointInRect(m, s.frame)) return s;
    for (NSScreen *s in NSScreen.screens) if (s.safeAreaInsets.top > 0) return s;
    return NSScreen.screens.firstObject;
}

/// Primary-screen height: Accessibility and CoreGraphics count y down from its top edge.
static CGFloat flip_height(void) { return NSScreen.screens.firstObject.frame.size.height; }

/// Writes [screen_x, screen_top_y, screen_w, screen_h, notch_w, notch_h, has_notch]; y runs down.
void nt_geometry(float *out, size_t cap) {
    if (cap < 7) return;
    NSScreen *s = notch_screen();
    NSRect f = s.frame;
    BOOL notch = s.safeAreaInsets.top > 0;
    CGFloat nw = notch ? f.size.width - s.auxiliaryTopLeftArea.size.width - s.auxiliaryTopRightArea.size.width : 180;
    CGFloat nh = notch ? s.safeAreaInsets.top : 28;
    out[0] = (float)f.origin.x;
    out[1] = (float)(flip_height() - NSMaxY(f));
    out[2] = (float)f.size.width;
    out[3] = (float)f.size.height;
    out[4] = (float)nw;
    out[5] = (float)nh;
    out[6] = notch ? 1.f : 0.f;
}

// ---------------------------------------------------------------- keys

enum { KEY_SWALLOW = 100, KEY_ESC = 101, KEY_ALL = 103, KEY_TALK = 104 };
/// Held longer than this, the key for talking means speaking instead of writing.
static const int64_t HOLD_MS = 350;
static EventHotKeyRef g_talk_key;
static unsigned g_press;       // counts presses, 0 while it is up
static EventHotKeyRef g_swallow_key;
static EventHotKeyRef g_crunch_key;
static EventHotKeyRef g_picker_keys[10];

/// `talk` when the key goes down, `talk:hold` when it stays there and `talk:up` once it is let go after that.
static void talk_pressed(BOOL down) {
    static unsigned count;
    static BOOL held;
    if (!down) {
        g_press = 0;
        if (held) push_event(@"talk:up");
        held = NO;
        return;
    }
    if (g_press) return;       // the key repeats
    unsigned mine = g_press = ++count;
    push_event(@"talk");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, HOLD_MS * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (g_press != mine) return;
        held = YES;
        push_event(@"talk:hold");
    });
}

/// Control-option J, next to the K that swallows. Sends `notalk` when another app has it.
static void talk_key(BOOL on) {
    if (on == (g_talk_key != NULL)) return;
    if (!on) { UnregisterEventHotKey(g_talk_key); g_talk_key = NULL; return; }
    EventHotKeyID hk = { 'BLDN', KEY_TALK };
    if (RegisterEventHotKey(kVK_ANSI_J, controlKey | optionKey, hk, GetApplicationEventTarget(), 0, &g_talk_key) != noErr) { g_talk_key = NULL; push_event(@"notalk"); }
}

static OSStatus on_key(EventHandlerCallRef next, EventRef event, void *ctx) {
    (void)next; (void)ctx;
    EventHotKeyID hk;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof hk, NULL, &hk) != noErr) return eventNotHandledErr;
    if (hk.signature != 'BLDN') return eventNotHandledErr;
    if (hk.id == KEY_TALK) { talk_pressed(GetEventKind(event) == kEventHotKeyPressed); return noErr; }
    if (GetEventKind(event) != kEventHotKeyPressed) return noErr;
    if (hk.id == KEY_SWALLOW) push_event(@"key");
    else if (hk.id == KEY_ALL) push_event(@"all");
    else if (hk.id == KEY_ESC) push_event(@"esc");
    else push_event([NSString stringWithFormat:@"digit:%u", hk.id]);
    return noErr;
}

/// Keys that reach the panel without taking focus from the user's app: 0 none, 1 the digits and Esc,
/// 2 Esc alone.
void nt_picker_keys(uint64_t mode) {
    static const UInt32 codes[9] = { kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9 };
    for (int i = 0; i < 10; i++) {
        BOOL on = mode == 1 || (mode == 2 && i == 9);
        if (on && !g_picker_keys[i]) {
            EventHotKeyID hk = { 'BLDN', i < 9 ? (UInt32)(i + 1) : KEY_ESC };
            RegisterEventHotKey(i < 9 ? codes[i] : kVK_Escape, 0, hk, GetApplicationEventTarget(), 0, &g_picker_keys[i]);
        } else if (!on && g_picker_keys[i]) {
            UnregisterEventHotKey(g_picker_keys[i]);
            g_picker_keys[i] = NULL;
        }
    }
}

/// Seconds since the user last pressed a key or a mouse button, anywhere.
float nt_idle_seconds(void) {
    double k = CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGEventKeyDown);
    double m = CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGEventLeftMouseDown);
    return (float)MIN(k, m);
}

// ---------------------------------------------------------------- pointer over the notch

/// How long the pointer rests on the notch before it opens, and may be gone before it closes.
static const int64_t REST_MS = 130, GRACE_MS = 160;
/// How far two fingers travel to count as a swipe, in points.
static const CGFloat SWIPE = 26;

static CGRect g_hot;      // bottom-left coordinates, as NSEvent reports them
static BOOL g_inside;     // what Blood was last told
static BOOL g_was_in;     // where the pointer was at the last look
static unsigned g_turn;
static BOOL g_open;       // the panel takes clicks
static BOOL g_hover = YES, g_swipes = YES;

static BOOL pointer_in(void) { return CGRectContainsPoint(g_hot, NSEvent.mouseLocation); }

static void tap_back(void) { [NSHapticFeedbackManager.defaultPerformer performFeedbackPattern:NSHapticFeedbackPatternAlignment performanceTime:NSHapticFeedbackPerformanceTimeNow]; }

/// Tells Blood when the pointer has settled on the notch or really left it.
static void check_pointer(void) {
    BOOL in = pointer_in();
    if (in == g_was_in) return;
    g_was_in = in;
    unsigned turn = ++g_turn;
    if (in == g_inside) return;
    // Opening is only for a free hand: a button held down belongs to another app.
    if (in && !g_open && (!g_hover || NSEvent.pressedMouseButtons)) return;
    int64_t wait = in ? (g_open ? 0 : REST_MS) : GRACE_MS;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, wait * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (turn != g_turn || pointer_in() != in) return;
        g_inside = in;
        if (in && !g_open) tap_back();
        push_event(in ? @"enter" : @"leave");
    });
}

/// Should macOS not tell of a move at all, the rounds of vital.m still find the pointer on the notch.
void look_for_pointer(void) { check_pointer(); }

/// The last events of a quick flick can get lost on their way here, and a pointer at rest sends no
/// more. So once it moves, this keeps looking until it finds the pointer twice in the same place.
static void look_again(void) {
    static BOOL due;
    static NSPoint last;
    if (due) return;
    due = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        due = NO;
        check_pointer();
        NSPoint at = NSEvent.mouseLocation;
        BOOL moving = !NSEqualPoints(at, last);
        last = at;
        if (moving) look_again();
    });
}

/// With hovering off, a click on the notch opens it.
static void check_click(void) {
    if (g_open && !pointer_in()) push_event(@"outside");
    if (g_hover || g_open || !pointer_in()) return;
    g_inside = YES;
    tap_back();
    push_event(@"enter");
}

/// Two fingers over the notch. Directions are those of the fingers, whatever the scroll setting.
static void check_swipe(NSEvent *e) {
    static CGFloat x, y;
    static BOOL done;
    if (!g_swipes || e.momentumPhase != NSEventPhaseNone) return;
    if (e.phase == NSEventPhaseBegan || e.phase == NSEventPhaseMayBegin) { x = y = 0; done = NO; }
    if (done || e.phase != NSEventPhaseChanged || !pointer_in()) return;
    CGFloat sign = e.directionInvertedFromDevice ? 1 : -1;
    x += sign * e.scrollingDeltaX;
    y += sign * e.scrollingDeltaY;
    if (MAX(fabs(x), fabs(y)) < SWIPE) return;
    done = YES;
    BOOL side = fabs(x) > fabs(y);
    if (side && !g_open) return;
    if (!side && y > 0) g_inside = YES;
    tap_back();
    push_event(side ? (x < 0 ? @"swipe:left" : @"swipe:right") : (y > 0 ? @"swipe:down" : @"swipe:up"));
}

/// Blood's kit takes events straight from the queue, so AppKit's own monitors never hear of those
/// over the open panel. This has a look at each one on its way through.
@interface NTApplication : NSApplication
@end

@implementation NTApplication

- (NSEvent *)nextEventMatchingMask:(NSEventMask)mask untilDate:(NSDate *)date inMode:(NSRunLoopMode)mode dequeue:(BOOL)take {
    NSEvent *e = [super nextEventMatchingMask:mask untilDate:date inMode:mode dequeue:take];
    if (take && e.type == NSEventTypeScrollWheel) check_swipe(e);
    return e;
}

@end

/// Tells the panel where the pointer is, in the panel's own coordinates.
static void send_pointer(NSPoint at) {
    NSPanel *p = notch_panel();
    if (!p) return;
    [NSApp postEvent:[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:p.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0] atStart:NO];
}

/// macOS reports the pointer only to a window that saw it come in, and the closed panel lets
/// everything through. So while the panel is open, its position is passed on from here.
static void follow_pointer(BOOL on) {
    static dispatch_source_t timer;
    static NSPoint last;
    if (on == (timer != nil)) return;
    if (!on) {
        dispatch_source_cancel(timer);
        timer = nil;
        send_pointer(NSMakePoint(-16, -16));   // nothing stays lit
        return;
    }
    last = NSMakePoint(NAN, NAN);
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC, 2 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        NSPoint m = NSEvent.mouseLocation;
        if (NSEqualPoints(m, last)) return;
        last = m;
        check_pointer();
        // A press belongs to the control it began on until it is let go.
        if (NSEvent.pressedMouseButtons == 0) send_pointer([notch_panel() convertPointFromScreen:m]);
    });
    dispatch_resume(timer);
}

/// Sets the area (y down) whose crossing sends `enter` and `leave`.
void nt_hot_area(float x, float y, float w, float h) {
    // One extra point on top: the pointer rests exactly on the screen edge.
    g_hot = CGRectMake(x, flip_height() - y - h, w, h + 1);
    check_pointer();
}

// ---------------------------------------------------------------- start

static void check_power(void);
static void power_changed(void *ctx) { (void)ctx; check_power(); }

static NSScreen *g_screen_seen;

/// Whether the notch's screen is showing an app on its own full-screen Space. macOS has no public
/// answer for an app in the background; should this one ever go away, the notch just never turns quiet.
static BOOL full_screen(void) {
    static int (*connection)(void);
    static CFArrayRef (*spaces)(int);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        connection = dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
        spaces = dlsym(RTLD_DEFAULT, "CGSCopyManagedDisplaySpaces");
    });
    if (!connection || !spaces) return NO;
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID([notch_screen().deviceDescription[@"NSScreenNumber"] unsignedIntValue]);
    NSString *mine = uuid ? CFBridgingRelease(CFUUIDCreateString(NULL, uuid)) : @"";
    if (uuid) CFRelease(uuid);
    for (NSDictionary *d in CFBridgingRelease(spaces(connection()))) {
        // A single entry called "Main" stands for every display when they share their Spaces.
        if ([d[@"Display Identifier"] isEqual:mine] || [d[@"Display Identifier"] isEqual:@"Main"]) return [d[@"Current Space"][@"type"] intValue] == 4;
    }
    return NO;
}

static void check_space(void) {
    static BOOL was;
    BOOL full = full_screen();
    if (full == was) return;
    was = full;
    push_event(full ? @"full:1" : @"full:0");
}

/// Announces a change of screen under the pointer, so the app can move the panel over.
static void check_screen(void) {
    NSScreen *s = notch_screen();
    if (s != g_screen_seen) {
        g_screen_seen = s;
        push_event(@"screen");
        check_space();
    }
}

/// Swallow shortcut presets: 0 control-option K, 1 control-option H, 2 control-option Space,
/// 3 option-command K. Shift with the combination swallows everything. Returns 1 on success;
/// on failure the old shortcuts stay registered and it returns 0.
uint64_t nt_hotkeys(uint64_t preset) {
    static const UInt32 codes[4] = { kVK_ANSI_K, kVK_ANSI_H, kVK_Space, kVK_ANSI_K };
    static const UInt32 mods[4] = { controlKey | optionKey, controlKey | optionKey, controlKey | optionKey, optionKey | cmdKey };
    if (preset > 3) return 0;
    EventHotKeyRef a = NULL, b = NULL;
    EventHotKeyID one = { 'BLDN', KEY_SWALLOW };
    EventHotKeyID all = { 'BLDN', KEY_ALL };
    if (RegisterEventHotKey(codes[preset], mods[preset], one, GetApplicationEventTarget(), 0, &a) != noErr) return 0;
    if (RegisterEventHotKey(codes[preset], mods[preset] | shiftKey, all, GetApplicationEventTarget(), 0, &b) != noErr) {
        UnregisterEventHotKey(a);
        return 0;
    }
    if (g_swallow_key) UnregisterEventHotKey(g_swallow_key);
    if (g_crunch_key) UnregisterEventHotKey(g_crunch_key);
    g_swallow_key = a;
    g_crunch_key = b;
    return 1;
}

/// macOS confirms an app's first capture with a dialog of its own. This asks for it at launch, so it
/// doesn't come up in the middle of the first fall.
static void capture_once(void) {
    NSUserDefaults *kept = NSUserDefaults.standardUserDefaults;
    if ([kept boolForKey:@"captured"] || !CGPreflightScreenCaptureAccess()) return;
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *content, NSError *error) {
        if (error || content.displays.count == 0) return;
        SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:content.displays.firstObject excludingWindows:@[]];
        SCStreamConfiguration *cfg = [[SCStreamConfiguration alloc] init];
        cfg.width = cfg.height = 16;
        [SCScreenshotManager captureImageWithFilter:filter configuration:cfg completionHandler:^(CGImageRef img, NSError *e) { if (img && !e) [kept setBool:YES forKey:@"captured"]; }];
    }];
}

/// Someone may have fetched a held window out of the Dock. Asks Blood to look once it has opened.
static void look_soon(void) {
    static BOOL waiting;
    if (waiting) return;
    waiting = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        waiting = NO;
        push_event(@"look");
    });
}

/// Whether this run is for a recording: terminals, lid and heat then follow a script.
static BOOL staged(void) { return getenv("BLOODYNOTCH_DEMO") != NULL; }

/// Starts the bridge. Returns the descriptor that becomes readable when events are waiting, or -1.
int32_t nt_start(void) {
    if (g_pipe[0] >= 0) return g_pipe[0];
    if (pipe(g_pipe) != 0) return -1;
    for (int i = 0; i < 2; i++) fcntl(g_pipe[i], F_SETFL, O_NONBLOCK);
    g_events = [NSMutableArray array];

    static const EventTypeSpec spec[2] = { { kEventClassKeyboard, kEventHotKeyPressed }, { kEventClassKeyboard, kEventHotKeyReleased } };
    InstallEventHandler(GetApplicationEventTarget(), on_key, 2, spec, NULL, NULL);
    // Hotkeys are registered by the app through nt_hotkeys once settings are known.

    // For scripts: USR1 is the shortcut, USR2 shows and hides the orbit, WINCH swallows all.
    static dispatch_source_t sources[3];
    static BOOL shown;
    for (int i = 0; i < 3; i++) {
        int number = i == 0 ? SIGUSR1 : i == 1 ? SIGUSR2 : SIGWINCH;
        signal(number, SIG_IGN);
        sources[i] = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, (uintptr_t)number, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(sources[i], ^{ push_event(i == 0 ? @"key" : i == 2 ? @"all" : (shown = !shown) ? @"enter" : @"leave"); });
        dispatch_resume(sources[i]);
    }

    NSEventMask mask = NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseDown | NSEventMaskScrollWheel;
    void (^seen)(NSEvent *) = ^(NSEvent *e) {
        if (e.type == NSEventTypeScrollWheel) { check_swipe(e); return; }
        if (e.type == NSEventTypeLeftMouseDown) { check_click(); return; }
        check_pointer();
        check_screen();
        look_again();
    };
    static id monitor;
    monitor = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:seen];
    if (object_getClass(NSApp) == NSApplication.class) object_setClass(NSApp, NTApplication.class);

    NSNotificationCenter *nc = NSWorkspace.sharedWorkspace.notificationCenter;
    void (^app_event)(NSNotification *) = ^(NSNotification *n) {
        NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
        if (app.bundleIdentifier) push_event([@"app:" stringByAppendingString:app.bundleIdentifier]);
        look_soon();
    };
    void (^front)(NSRunningApplication *) = ^(NSRunningApplication *app) { if (app) push_event([NSString stringWithFormat:@"front:%d", app.processIdentifier]); };
    [nc addObserverForName:NSWorkspaceDidLaunchApplicationNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:app_event];
    [nc addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        app_event(n);
        front(n.userInfo[NSWorkspaceApplicationKey]);
    }];
    front(NSWorkspace.sharedWorkspace.frontmostApplication);
    [nc addObserverForName:NSWorkspaceDidUnhideApplicationNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { (void)n; look_soon(); }];
    [nc addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { (void)n; push_event(@"wake"); }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *n) { (void)n; push_event(@"screen"); }];
    [nc addObserverForName:NSWorkspaceActiveSpaceDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { (void)n; check_space(); }];
    check_space();
    // Battery: the system tells us whenever the power source changes.
    CFRunLoopSourceRef power = IOPSNotificationCreateRunLoopSource(power_changed, NULL);
    if (power) { CFRunLoopAddSource(CFRunLoopGetMain(), power, kCFRunLoopCommonModes); CFRelease(power); }
    check_power();
    capture_once();
    if (!staged()) heat_watch();
    // On stage the events come from a script; see BLOODYNOTCH_DEMO in main.blood.
    else [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"com.kpostaagasi.bloodynotch.stage" object:nil queue:NSOperationQueue.mainQueue
                                                                usingBlock:^(NSNotification *n) { if ([n.object isKindOfClass:NSString.class]) push_event(n.object); }];
    return g_pipe[0];
}

NSPanel *notch_panel(void) {
    for (NSWindow *w in NSApp.windows) if ([w isKindOfClass:NSPanel.class] && [w.title isEqual:@"BloodyNotch"]) return (NSPanel *)w;
    return nil;
}

/// Hangs the notch panel from the top edge, above the menu bar and the animation overlay.
/// (`ui` itself refuses positions inside the menu bar.)
void nt_place_panel(void) {
    NSPanel *p = notch_panel();
    if (!p) return;
    NSRect s = notch_screen().frame;
    p.level = NSStatusWindowLevel + 2;
    // Seen on every Space and over full-screen apps.
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary
        | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    [p setFrameOrigin:NSMakePoint(NSMidX(s) - p.frame.size.width / 2, NSMaxY(s) - p.frame.size.height)];
    if (NSApp.activationPolicy != NSApplicationActivationPolicyAccessory) [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
}

/// At rest the panel lets every click through to the menu bar under it.
void nt_panel_clicks(uint64_t on) {
    g_open = on != 0;
    notch_panel().ignoresMouseEvents = on == 0;
    follow_pointer(g_open);
}

// ---------------------------------------------------------------- permissions

/// Bit 0: Accessibility. Bit 1: Screen Recording.
uint64_t nt_permissions(void) {
    sound_retry();   // Accessibility may have been granted since the last look
    return (AXIsProcessTrusted() ? 1u : 0u) | (CGPreflightScreenCaptureAccess() ? 2u : 0u);
}

/// Asks for permission `which` (same bits, 3 for the camera) and opens its System Settings page.
void nt_ask_permission(uint64_t which) {
    NSString *pane = nil;
    if (which == 1) {
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge id)kAXTrustedCheckOptionPrompt : @YES });
        pane = @"Privacy_Accessibility";
    } else if (which == 3) {
        pane = @"Privacy_Camera";
    } else {
        CGRequestScreenCaptureAccess();
        pane = @"Privacy_ScreenCapture";
    }
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:pane]]];
}

// ---------------------------------------------------------------- other apps' windows

static NSMutableDictionary<NSNumber *, id> *g_windows;   // window id -> AXUIElement
static NSMutableSet<NSNumber *> *g_app_hidden;           // windows put away by hiding their whole app

static id ax_get(AXUIElementRef e, CFStringRef attr) {
    CFTypeRef v = NULL;
    return AXUIElementCopyAttributeValue(e, attr, &v) == kAXErrorSuccess ? CFBridgingRelease(v) : nil;
}

static BOOL ax_true(AXUIElementRef e, CFStringRef attr) {
    id v = ax_get(e, attr);
    return [v isKindOfClass:NSNumber.class] && [v boolValue];
}

static CGRect ax_frame(AXUIElementRef e) {
    CGPoint p = CGPointZero;
    CGSize s = CGSizeZero;
    id pv = ax_get(e, kAXPositionAttribute), sv = ax_get(e, kAXSizeAttribute);
    if (pv) AXValueGetValue((__bridge AXValueRef)pv, kAXValueTypeCGPoint, &p);
    if (sv) AXValueGetValue((__bridge AXValueRef)sv, kAXValueTypeCGSize, &s);
    return (CGRect){ p, s };
}

static AXUIElementRef window_ref(uint64_t wid) { return (__bridge AXUIElementRef)g_windows[@(wid)]; }

static NSArray *standard_windows(AXUIElementRef app) {
    NSMutableArray *out = [NSMutableArray array];
    for (id w in ax_get(app, kAXWindowsAttribute)) {
        if ([ax_get((__bridge AXUIElementRef)w, kAXSubroleAttribute) isEqual:(__bridge id)kAXStandardWindowSubrole]) [out addObject:w];
    }
    return out;
}

/// The page or document in the window, so it can be reopened after its app has quit.
static NSString *window_link(AXUIElementRef w) {
    NSString *doc = ax_get(w, kAXDocumentAttribute);
    return [doc isKindOfClass:NSString.class] ? doc : @"";
}

/// Describes the focused window of the frontmost app as JSON, or `{"error":"..."}`.
uint64_t nt_focused_window(uint8_t *out, size_t cap) {
    @autoreleasepool {
        if (!g_windows) { g_windows = [NSMutableDictionary dictionary]; g_app_hidden = [NSMutableSet set]; }
        if (!AXIsProcessTrusted()) return copy_out(@"{\"error\":\"permission\"}", out, cap);
        NSRunningApplication *app = NSWorkspace.sharedWorkspace.frontmostApplication;
        if (!app || app.processIdentifier == getpid()) return copy_out(@"{\"error\":\"none\"}", out, cap);
        AXUIElementRef ax = AXUIElementCreateApplication(app.processIdentifier);
        AXUIElementSetMessagingTimeout(ax, 0.6f);
        id win = ax_get(ax, kAXFocusedWindowAttribute) ?: ax_get(ax, kAXMainWindowAttribute);
        CFRelease(ax);
        if (!win) return copy_out(@"{\"error\":\"none\"}", out, cap);
        AXUIElementRef w = (__bridge AXUIElementRef)win;
        if (ax_true(w, CFSTR("AXFullScreen"))) return copy_out(@"{\"error\":\"fullscreen\"}", out, cap);
        CGWindowID wid = 0;
        if (_AXUIElementGetWindow(w, &wid) != kAXErrorSuccess || wid == 0) return copy_out(@"{\"error\":\"none\"}", out, cap);
        g_windows[@(wid)] = win;
        CGRect f = ax_frame(w), home;
        NSString *title = ax_get(w, kAXTitleAttribute);
        BOOL carried = hand_home(wid, &home);
        NSDictionary *info = @{
            @"error" : @"",
            @"wid" : @(wid),
            @"pid" : @(app.processIdentifier),
            @"bundle" : app.bundleIdentifier ?: @"",
            @"app" : app.localizedName ?: @"",
            @"path" : app.bundleURL.path ?: @"",
            @"title" : [title isKindOfClass:NSString.class] ? title : @"",
            @"link" : window_link(w),
            @"x" : @((int)f.origin.x), @"y" : @((int)f.origin.y),
            @"w" : @((int)f.size.width), @"h" : @((int)f.size.height),
            // Fed by hand: it goes back to where it was picked up.
            @"home" : carried ? @[ @((int)home.origin.x), @((int)home.origin.y), @((int)home.size.width), @((int)home.size.height) ] : @[],
        };
        return copy_out(json_text(info), out, cap);
    }
}

/// Every ordinary on-screen window of other apps, front to back, as a JSON array.
uint64_t nt_all_windows(uint8_t *out, size_t cap) {
    @autoreleasepool {
        if (!g_windows) { g_windows = [NSMutableDictionary dictionary]; g_app_hidden = [NSMutableSet set]; }
        if (!AXIsProcessTrusted()) return copy_out(@"[]", out, cap);
        NSMutableArray *result = [NSMutableArray array];
        NSArray *list = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
        NSMutableDictionary<NSNumber *, NSArray *> *of_app = [NSMutableDictionary dictionary];
        for (NSDictionary *info in list) {
            if (result.count >= 24) break;
            if ([info[(id)kCGWindowLayer] intValue] != 0) continue;
            pid_t pid = [info[(id)kCGWindowOwnerPID] intValue];
            if (pid == getpid()) continue;
            CGWindowID wid = [info[(id)kCGWindowNumber] unsignedIntValue];
            NSDictionary *b = info[(id)kCGWindowBounds];
            if ([b[@"Width"] doubleValue] < 220 || [b[@"Height"] doubleValue] < 140) continue;
            if ([info[(id)kCGWindowAlpha] doubleValue] < 0.05) continue;
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
            if (!app || app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
            if (!of_app[@(pid)]) {
                AXUIElementRef ax = AXUIElementCreateApplication(pid);
                AXUIElementSetMessagingTimeout(ax, 0.25f);
                of_app[@(pid)] = ax_get(ax, kAXWindowsAttribute) ?: @[];
                CFRelease(ax);
            }
            id found = nil;
            for (id aw in of_app[@(pid)]) {
                CGWindowID other = 0;
                if (_AXUIElementGetWindow((__bridge AXUIElementRef)aw, &other) == kAXErrorSuccess && other == wid) { found = aw; break; }
            }
            if (!found) continue;
            AXUIElementRef w = (__bridge AXUIElementRef)found;
            if (ax_true(w, CFSTR("AXFullScreen")) || ax_true(w, kAXMinimizedAttribute)) continue;
            g_windows[@(wid)] = found;
            CGRect f = ax_frame(w);
            NSString *title = ax_get(w, kAXTitleAttribute);
            [result addObject:@{
                @"error" : @"", @"wid" : @(wid), @"pid" : @(pid),
                @"bundle" : app.bundleIdentifier ?: @"", @"app" : app.localizedName ?: @"", @"path" : app.bundleURL.path ?: @"",
                @"title" : [title isKindOfClass:NSString.class] ? title : @"",
                @"link" : window_link(w),
                @"x" : @((int)f.origin.x), @"y" : @((int)f.origin.y), @"w" : @((int)f.size.width), @"h" : @((int)f.size.height),
            }];
        }
        return copy_out(json_text(result), out, cap);
    }
}

/// Finds a window again after a restart of BloodyNotch. Returns 1 when it still exists.
uint64_t nt_find_window(uint64_t wid, uint64_t pid) {
    if (!g_windows) { g_windows = [NSMutableDictionary dictionary]; g_app_hidden = [NSMutableSet set]; }
    if (g_windows[@(wid)]) return 1;
    AXUIElementRef ax = AXUIElementCreateApplication((pid_t)pid);
    AXUIElementSetMessagingTimeout(ax, 0.6f);
    for (id w in ax_get(ax, kAXWindowsAttribute)) {
        CGWindowID id_ = 0;
        if (_AXUIElementGetWindow((__bridge AXUIElementRef)w, &id_) == kAXErrorSuccess && id_ == wid) g_windows[@(wid)] = w;
    }
    CFRelease(ax);
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:(pid_t)pid];
    if (g_windows[@(wid)] && app.hidden) [g_app_hidden addObject:@(wid)];
    return g_windows[@(wid)] ? 1 : 0;
}

/// 0: the window is gone. 1: it is still put away. 2: it is on screen.
uint64_t nt_window_state(uint64_t wid) {
    AXUIElementRef w = window_ref(wid);
    if (!w) return 0;
    CFTypeRef v = NULL;
    AXUIElementSetMessagingTimeout(w, 0.4f);    // a frozen app must not freeze the notch
    AXError err = AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute, &v);
    AXUIElementSetMessagingTimeout(w, 0);
    if (v) { BOOL min = CFBooleanGetValue(v); CFRelease(v); if (min) return 1; }
    if (err == kAXErrorInvalidUIElement) return 0;
    pid_t pid = 0;
    AXUIElementGetPid(w, &pid);
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (!app || app.terminated) return 0;
    if (err == kAXErrorCannotComplete) return 1;    // no answer says nothing, so it stays where it was put
    return app.hidden ? 1 : 2;
}

static pid_t pid_of(uint64_t wid) {
    pid_t pid = 0;
    AXUIElementRef w = window_ref(wid);
    return w && AXUIElementGetPid(w, &pid) == kAXErrorSuccess ? pid : 0;
}

/// Whether every window the app shows is one of `wids`.
static BOOL shows_only(pid_t pid, NSSet<NSNumber *> *wids) {
    AXUIElementRef ax = AXUIElementCreateApplication(pid);
    AXUIElementSetMessagingTimeout(ax, 0.25f);
    BOOL only = YES;
    for (id w in standard_windows(ax)) {
        CGWindowID wid = 0;
        if (ax_true((__bridge AXUIElementRef)w, kAXMinimizedAttribute)) continue;
        if (_AXUIElementGetWindow((__bridge AXUIElementRef)w, &wid) != kAXErrorSuccess || ![wids containsObject:@(wid)]) only = NO;
    }
    CFRelease(ax);
    return only;
}

static BOOL tuck(AXUIElementRef w);

/// Looks after apps that should be hidden. One that macOS has pulled to the front meanwhile is hidden
/// again, and if it still won't go, its windows are minimized.
static void stay_away(int tries) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 160 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        BOOL again = NO;
        for (NSNumber *n in g_app_hidden.allObjects) {
            NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid_of(n.unsignedLongLongValue)];
            if (!app || app.hidden) continue;
            if (tries > 1) { [app hide]; again = YES; continue; }
            tuck(window_ref(n.unsignedLongLongValue));
            [g_app_hidden removeObject:n];
        }
        if (again) stay_away(tries - 1);
    });
}

/// Windows about to be put away in one go. An app that loses all of its windows is hidden, which is
/// instant and shows nothing; the others are left to `nt_put_away`.
static void away_together(NSArray<NSNumber *> *wids) {
    NSSet<NSNumber *> *going = [NSSet setWithArray:wids];
    [g_app_hidden minusSet:going];
    NSMutableOrderedSet<NSNumber *> *found = [NSMutableOrderedSet orderedSet];
    for (NSNumber *n in wids) if (pid_of(n.unsignedLongLongValue)) [found addObject:@(pid_of(n.unsignedLongLongValue))];
    NSArray<NSNumber *> *pids = found.array;
    if (!pids.count) return;
    BOOL *whole = calloc(pids.count, sizeof(BOOL));
    // Each app answers for itself, so they can all be asked at once.
    dispatch_apply(pids.count, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^(size_t i) { whole[i] = shows_only(pids[i].intValue, going); });
    // Back to front: when the app in front goes, macOS turns to the next one, which must be gone by then.
    for (NSUInteger i = pids.count; i-- > 0;) {
        if (!whole[i]) continue;
        // `hide` often answers NO and hides anyway; `stay_away` looks at what came of it.
        [[NSRunningApplication runningApplicationWithProcessIdentifier:pids[i].intValue] hide];
        for (NSNumber *n in wids) if (pid_of(n.unsignedLongLongValue) == pids[i].intValue) [g_app_hidden addObject:n];
    }
    free(whole);
    stay_away(4);
}

/// Moves the window into the screen corner, where the Dock's own animation stays out of sight, and
/// minimizes it.
static BOOL tuck(AXUIElementRef w) {
    NSRect s = NSScreen.screens.firstObject.frame;
    CGPoint corner = { s.size.width - 2, s.size.height - 2 };
    AXValueRef v = AXValueCreate(kAXValueTypeCGPoint, &corner);
    AXUIElementSetAttributeValue(w, kAXPositionAttribute, v);
    CFRelease(v);
    return AXUIElementSetAttributeValue(w, kAXMinimizedAttribute, kCFBooleanTrue) == kAXErrorSuccess;
}

/// Windows about to come back in one go. When their app was hidden, those of its windows that stay
/// behind are minimized instead, or they would all show up.
static void back_together(NSArray<NSNumber *> *wids) {
    NSMutableSet<NSNumber *> *apps = [NSMutableSet set];
    for (NSNumber *n in wids) if ([g_app_hidden containsObject:n]) [apps addObject:@(pid_of(n.unsignedLongLongValue))];
    for (NSNumber *n in g_app_hidden.allObjects) {
        if ([wids containsObject:n] || ![apps containsObject:@(pid_of(n.unsignedLongLongValue))]) continue;
        tuck(window_ref(n.unsignedLongLongValue));
        [g_app_hidden removeObject:n];
    }
}

/// Puts the window away without closing it.
uint64_t nt_put_away(uint64_t wid) {
    AXUIElementRef w = window_ref(wid);
    if (!w) return 0;
    if ([g_app_hidden containsObject:@(wid)]) return 1;   // gone with its app
    CGRect before = ax_frame(w);
    if (tuck(w)) return 1;
    AXValueRef v = AXValueCreate(kAXValueTypeCGPoint, &before.origin);
    AXUIElementSetAttributeValue(w, kAXPositionAttribute, v);
    CFRelease(v);
    return 0;
}

static dispatch_queue_t lift_queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("bloodynotch.lift", DISPATCH_QUEUE_SERIAL); });
    return q;
}

/// Opens a minimized window in the screen corner while the return animation plays, so the Dock's
/// own animation is over before `nt_bring_back` moves the window into place. Runs off the main
/// thread, because an app may hold the call until its window has opened.
void nt_lift(uint64_t wid) {
    id held = g_windows[@(wid)];
    if (!held || [g_app_hidden containsObject:@(wid)]) return;
    NSRect s = NSScreen.screens.firstObject.frame;
    CGPoint corner = { s.size.width - 2, s.size.height - 2 };
    dispatch_async(lift_queue(), ^{
        AXUIElementRef w = (__bridge AXUIElementRef)held;
        if (!ax_true(w, kAXMinimizedAttribute)) return;
        AXValueRef v = AXValueCreate(kAXValueTypeCGPoint, &corner);
        AXUIElementSetAttributeValue(w, kAXPositionAttribute, v);
        CFRelease(v);
        AXUIElementSetAttributeValue(w, kAXMinimizedAttribute, kCFBooleanFalse);
    });
}

/// Brings an app to the front. Activation from the background can be declined; Accessibility is
/// allowed to insist.
static void bring_forward(pid_t pid) {
    [[NSRunningApplication runningApplicationWithProcessIdentifier:pid] activateWithOptions:0];
    AXUIElementRef ax = AXUIElementCreateApplication(pid);
    AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute, kCFBooleanTrue);
    CFRelease(ax);
}

static void set_point(AXUIElementRef w, CGPoint p) {
    AXValueRef v = AXValueCreate(kAXValueTypeCGPoint, &p);
    AXUIElementSetAttributeValue(w, kAXPositionAttribute, v);
    CFRelease(v);
}

/// Gives a window its place and its size, where they are not right yet. macOS changes the size of a
/// window that reaches down to the Dock when it is set there, so that happens at the top of the screen.
static void put_at(AXUIElementRef w, CGPoint p, CGSize s) {
    CGRect at = ax_frame(w);
    if (fabs(at.size.width - s.width) > 1 || fabs(at.size.height - s.height) > 1) {
        CGPoint free = p;
        for (NSScreen *one in NSScreen.screens) {
            CGFloat top = flip_height() - NSMaxY(one.frame);
            if (p.x >= NSMinX(one.frame) && p.x < NSMaxX(one.frame) && p.y >= top && p.y < top + NSHeight(one.frame)) free.y = flip_height() - NSMaxY(one.visibleFrame);
        }
        AXValueRef v = AXValueCreate(kAXValueTypeCGSize, &s);
        set_point(w, free);
        AXUIElementSetAttributeValue(w, kAXSizeAttribute, v);
        CFRelease(v);
        at = ax_frame(w);
    }
    if (fabs(at.origin.x - p.x) > 1 || fabs(at.origin.y - p.y) > 1) set_point(w, p);
}

/// macOS lifts a window off the Dock while its app comes back, and one that was let go at the top edge
/// may still be stretched. This looks a few times and puts it down again, until somebody takes hold of it.
static void hold_place(id window, CGPoint p, CGSize s, int looks) {
    if (!window || looks == 0 || NSEvent.pressedMouseButtons) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 90 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        AXUIElementRef w = (__bridge AXUIElementRef)window;
        if (ax_frame(w).size.width > 0) put_at(w, p, s);
        // A window that can't have this size any more would jump at every look.
        CGSize got = ax_frame(w).size;
        BOOL fits = fabs(got.width - s.width) <= 1 && fabs(got.height - s.height) <= 1;
        hold_place(window, p, s, fits ? looks - 1 : MAX(looks - 6, 0));
    });
}

/// Windows given back while BloodyNotch quits. There is no later look then, so `settle` waits for them.
static NSMutableArray *g_leaving;

static void stay(id window, CGPoint p, CGSize s) {
    if (g_leaving && window) [g_leaving addObject:@[ window, [NSValue valueWithPoint:p], [NSValue valueWithSize:s] ]];
    else hold_place(window, p, s, 12);
}

static void settle(void) {
    for (int i = 0; i < 7 && g_leaving.count; i++) {
        usleep(90000);
        for (NSArray *one in g_leaving) {
            AXUIElementRef w = (__bridge AXUIElementRef)one[0];
            if (ax_frame(w).size.width > 0) put_at(w, [one[1] pointValue], [one[2] sizeValue]);
        }
    }
    g_leaving = nil;
}

/// Brings the window back to its old place, in front. Returns 0 when it no longer exists.
uint64_t nt_bring_back(uint64_t wid, float x, float y, float width, float height) {
    dispatch_sync(lift_queue(), ^{});   // a lift still under way finishes first
    AXUIElementRef w = window_ref(wid);
    if (!w || nt_window_state(wid) == 0) return 0;
    pid_t pid = 0;
    AXUIElementGetPid(w, &pid);
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    CGPoint p = { x, y };
    CGSize s = { width, height };
    if ([g_app_hidden containsObject:@(wid)]) [app unhide];
    // A window that went away with its app is still in its place. Moving it there again would make
    // the app push it back from the edge of the screen.
    CGRect at = ax_frame(w);
    BOOL moved = fabs(at.origin.x - x) > 1 || fabs(at.origin.y - y) > 1 || fabs(at.size.width - width) > 1 || fabs(at.size.height - height) > 1;
    if (moved || ax_true(w, kAXMinimizedAttribute)) {
        set_point(w, p);
        AXUIElementSetAttributeValue(w, kAXMinimizedAttribute, kCFBooleanFalse);
        put_at(w, p, s);
    }
    AXUIElementPerformAction(w, kAXRaiseAction);
    bring_forward(pid);
    stay(g_windows[@(wid)], p, s);
    [g_app_hidden removeObject:@(wid)];
    [g_windows removeObjectForKey:@(wid)];
    return 1;
}

/// An app that was opened again brings its windows along as new ones, those from the notch in the Dock.
/// Finds the one that shows `link`.
static id window_showing(NSString *path, NSString *link, pid_t *pid) {
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
        if (![app.bundleURL.path isEqual:path]) continue;
        AXUIElementRef ax = AXUIElementCreateApplication(app.processIdentifier);
        AXUIElementSetMessagingTimeout(ax, 0.6f);
        id found = nil;
        for (id w in standard_windows(ax)) if (!found && [window_link((__bridge AXUIElementRef)w) isEqual:link]) found = w;
        CFRelease(ax);
        if (found) { *pid = app.processIdentifier; return found; }
    }
    return nil;
}

/// Brings that new window to the old place. NO when no app that runs has one.
static BOOL revive(NSString *path, NSString *link, CGRect r) {
    pid_t pid = 0;
    id again = link.length ? window_showing(path, link, &pid) : nil;
    if (!again) return NO;
    AXUIElementRef w = (__bridge AXUIElementRef)again;
    AXUIElementSetAttributeValue(w, kAXMinimizedAttribute, kCFBooleanFalse);
    put_at(w, r.origin, r.size);
    AXUIElementPerformAction(w, kAXRaiseAction);
    bring_forward(pid);
    stay(again, r.origin, r.size);
    return YES;
}

/// Brings back a window that no longer exists: the new one with its document, or the document itself, or
/// at least its app.
void nt_reopen(const uint8_t *path, size_t path_len, const uint8_t *link, size_t link_len, float x, float y, float width, float height) {
    NSString *where = text_in(path, path_len), *l = text_in(link, link_len);
    if (revive(where, l, CGRectMake(x, y, width, height))) return;
    NSURL *app = [NSURL fileURLWithPath:where];
    NSURL *doc = l.length ? ([NSURL URLWithString:l].scheme ? [NSURL URLWithString:l] : [NSURL fileURLWithPath:l]) : nil;
    NSWorkspaceOpenConfiguration *c = [NSWorkspaceOpenConfiguration configuration];
    if (doc) [NSWorkspace.sharedWorkspace openURLs:@[ doc ] withApplicationAtURL:app configuration:c completionHandler:nil];
    else [NSWorkspace.sharedWorkspace openApplicationAtURL:app configuration:c completionHandler:nil];
}

/// The most recently used apps as a JSON array of {bundle, app, path}, newest first.
uint64_t nt_recent_apps(uint8_t *out, size_t cap) {
    @autoreleasepool {
        NSMutableArray *found = [NSMutableArray array];
        for (NSString *dir in @[ @"/Applications", @"/System/Applications", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"] ]) {
            for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
                if (![name.pathExtension isEqual:@"app"]) continue;
                NSString *path = [dir stringByAppendingPathComponent:name];
                NSBundle *b = [NSBundle bundleWithPath:path];
                if (!b.bundleIdentifier || [b.bundleIdentifier isEqual:NSBundle.mainBundle.bundleIdentifier]) continue;
                MDItemRef item = MDItemCreate(NULL, (__bridge CFStringRef)path);
                NSDate *used = item ? CFBridgingRelease(MDItemCopyAttribute(item, kMDItemLastUsedDate)) : nil;
                if (item) CFRelease(item);
                [found addObject:@{ @"bundle" : b.bundleIdentifier, @"app" : [[NSFileManager.defaultManager displayNameAtPath:path] stringByDeletingPathExtension],
                                    @"path" : path, @"used" : @(used.timeIntervalSince1970) }];
            }
        }
        [found sortUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"used" ascending:NO] ]];
        NSMutableArray *top = [NSMutableArray array];
        for (NSDictionary *d in found) {
            if (top.count == 9) break;
            [top addObject:@{ @"bundle" : d[@"bundle"], @"app" : d[@"app"], @"path" : d[@"path"] }];
        }
        return copy_out(json_text(top), out, cap);
    }
}

// ---------------------------------------------------------------- snapshots

static NSMutableDictionary<NSNumber *, id> *g_shots;   // window id -> CGImage

/// Shown when Screen Recording is not allowed: a plain card with the app's icon.
static CGImageRef stand_in(NSString *path, CGSize size) CF_RETURNS_RETAINED {
    size_t w = MAX(1, (size_t)size.width), h = MAX(1, (size_t)size.height);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
    [[NSColor colorWithWhite:0.13 alpha:1] setFill];
    [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 0, w, h) xRadius:12 yRadius:12] fill];
    CGFloat side = MIN(160, MIN(w, h) * 0.5);
    [[NSWorkspace.sharedWorkspace iconForFile:path] drawInRect:NSMakeRect((w - side) / 2, (h - side) / 2, side, side)];
    [NSGraphicsContext restoreGraphicsState];
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return img;
}

/// What `nt_snapshot` was asked for and hasn't delivered yet: enough to draw the plain card.
@interface NTAsk : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, assign) CGSize size;
@end
@implementation NTAsk
@end

/// Pictures taken before anybody asked, because the lid is on its way down. They are good for a moment.
static NSMutableDictionary<NSNumber *, id> *g_early;
static CFTimeInterval g_early_at;
static const CFTimeInterval FRESH = 2;
static NSMutableDictionary<NSNumber *, NTAsk *> *g_asked;
static NSMutableSet<NSNumber *> *g_due;   // being photographed right now

static BOOL early_is_fresh(void) { return CFAbsoluteTimeGetCurrent() - g_early_at < FRESH; }

/// A picture has come in, or NULL for a window that can't be photographed.
static void picture_in(NSNumber *wid, CGImageRef img) {
    [g_due removeObject:wid];
    NTAsk *ask = g_asked[wid];
    if (!ask) { if (img && early_is_fresh()) g_early[wid] = (__bridge id)img; return; }
    [g_asked removeObjectForKey:wid];
    g_shots[wid] = img ? (__bridge id)img : CFBridgingRelease(stand_in(ask.path, ask.size));
    push_event([NSString stringWithFormat:@"shot:%@", wid]);
}

/// Photographs `wids`, or every window on the screen when there are none. One look at the screen is
/// enough for all of them.
static void photograph(NSArray<NSNumber *> *wids) {
    for (NSNumber *wid in wids) [g_due addObject:wid];
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *content, NSError *error) {
        NSMutableDictionary<NSNumber *, SCWindow *> *found = [NSMutableDictionary dictionary];
        for (SCWindow *w in error ? @[] : content.windows) {
            BOOL normal = w.windowLayer == 0 && w.frame.size.width >= 220 && w.frame.size.height >= 140;
            if (wids ? [wids containsObject:@(w.windowID)] : normal && found.count < 12) found[@(w.windowID)] = w;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            for (NSNumber *wid in wids) if (!found[wid]) picture_in(wid, NULL);
            for (NSNumber *wid in found) [g_due addObject:wid];
        });
        for (NSNumber *wid in found) {
            SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:found[wid]];
            SCStreamConfiguration *cfg = [[SCStreamConfiguration alloc] init];
            cfg.width = (size_t)(filter.contentRect.size.width * filter.pointPixelScale);
            cfg.height = (size_t)(filter.contentRect.size.height * filter.pointPixelScale);
            cfg.showsCursor = NO;
            cfg.ignoreShadowsSingleWindow = YES;
            [SCScreenshotManager captureImageWithFilter:filter configuration:cfg completionHandler:^(CGImageRef img, NSError *e) {
                id kept = e ? nil : (__bridge id)img;
                dispatch_async(dispatch_get_main_queue(), ^{ picture_in(wid, (__bridge CGImageRef)kept); });
            }];
        }
    }];
}

static void warm_player(void);

static void make_albums(void) {
    if (g_shots) return;
    g_shots = [NSMutableDictionary dictionary];
    g_early = [NSMutableDictionary dictionary];
    g_asked = [NSMutableDictionary dictionary];
    g_due = [NSMutableSet set];
}

/// The windows may fall in a moment: gets their pictures and the animation ready.
static void prime(void) {
    if (!CGPreflightScreenCaptureAccess()) return;
    make_albums();
    warm_player();
    g_early_at = CFAbsoluteTimeGetCurrent();
    [g_early removeAllObjects];
    photograph(nil);
    // Nothing fell, so nothing is kept.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((FRESH + 0.5) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (!early_is_fresh()) [g_early removeAllObjects]; });
}

/// Photographs the window, then sends `shot:<wid>`. A picture that is still kept is used again.
void nt_snapshot(uint64_t wid, const uint8_t *path, size_t path_len, float w, float h) {
    NSNumber *key = @(wid);
    make_albums();
    warm_player();
    if (!g_shots[key] && g_early[key] && early_is_fresh()) g_shots[key] = g_early[key];
    [g_early removeObjectForKey:key];
    if (g_shots[key]) { push_event([NSString stringWithFormat:@"shot:%llu", wid]); return; }
    NTAsk *ask = [[NTAsk alloc] init];
    ask.path = text_in(path, path_len);
    ask.size = CGSizeMake(w, h);
    g_asked[key] = ask;
    if (!CGPreflightScreenCaptureAccess()) { picture_in(key, NULL); return; }
    if ([g_due containsObject:key] && early_is_fresh()) return;
    // Blood asks for one window after the other; they are photographed together.
    static NSMutableArray<NSNumber *> *waiting;
    if (waiting) { [waiting addObject:key]; return; }
    waiting = [NSMutableArray arrayWithObject:key];
    dispatch_async(dispatch_get_main_queue(), ^{
        NSArray<NSNumber *> *all = waiting;
        waiting = nil;
        photograph(all);
    });
}

void nt_forget_snapshot(uint64_t wid) { [g_shots removeObjectForKey:@(wid)]; }

NSData *window_picture(uint32_t wid) {
    id img = g_shots[@(wid)];
    if (!img) return nil;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:(__bridge CGImageRef)img];
    return [rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{ NSImageCompressionFactor : @0.82 }];
}

// ---------------------------------------------------------------- mesh animation

typedef struct { float x, y, shade; } Vertex;   // screen points, y down; shade 1 = untouched

static NSString *const kShader =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "struct V { packed_float2 pos; float shade; };\n"
     "struct U { float2 size; float mix_; uint cols; uint rows; };\n"
     "struct O { float4 pos [[position]]; float2 uv; float shade; };\n"
     "vertex O vs(uint i [[vertex_id]], const device V *a [[buffer(0)]], const device V *b [[buffer(1)]], constant U &u [[buffer(2)]]) {\n"
     "  float2 p = mix(float2(a[i].pos), float2(b[i].pos), u.mix_);\n"
     "  O o; o.pos = float4(p.x / u.size.x * 2 - 1, 1 - p.y / u.size.y * 2, 0, 1);\n"
     "  o.uv = float2(float(i % u.cols) / float(u.cols - 1), float(i / u.cols) / float(u.rows - 1));\n"
     "  o.shade = mix(a[i].shade, b[i].shade, u.mix_); return o; }\n"
     "fragment float4 fs(O in [[stage_in]], texture2d<float> t [[texture(0)]]) {\n"
     "  constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);\n"
     "  float4 c = t.sample(s, in.uv);\n"
     // On the way in the window turns to blood: first its light parts, then all of it.
     "  float k = saturate(in.shade); float l = dot(c.rgb, float3(0.30, 0.59, 0.11));\n"
     "  float3 blood = float3(0.863, 0.122, 0.227) * (0.62 + 0.38 * l);\n"
     "  float turn = smoothstep(0.04 + 0.3 * (1 - l), 0.75, 1 - k);\n"
     "  float3 rgb = mix(c.rgb, mix(blood * c.a, float3(0.863, 0.122, 0.227) * c.a, smoothstep(0.7, 1.0, 1 - k)), turn);\n"
     "  return float4(rgb, c.a); }\n";

/// One window of the animation.
@interface NTAct : NSObject
@property (nonatomic, strong) id picture;   // CGImage, until the texture is made
@property (nonatomic, strong) id<MTLTexture> texture;
@property (nonatomic, strong) id<MTLBuffer> vertices;
@property (nonatomic, assign) double wait;
@end
@implementation NTAct
@end

@interface NTPlayer : NSObject
@property (nonatomic, strong) NSPanel *panel;
@property (nonatomic, strong) CAMetalLayer *layer;
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLCommandQueue> queue;
@property (nonatomic, strong) id<MTLRenderPipelineState> pipeline;
@property (nonatomic, strong) id<MTLBuffer> indices;
@property (nonatomic, strong) NSMutableArray<NTAct *> *acts;   // front first
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, assign) NSUInteger cols, rows, frames, indexCount;
@property (nonatomic, assign) double seconds, longest, began, covered;
@property (nonatomic, assign) BOOL backwards, started, going;
@end

@implementation NTPlayer

/// Makes what the graphics chip needs. Takes a while the first time, so it may be called ahead, from
/// any thread.
- (BOOL)compile {
    @synchronized(self) { return self.pipeline || [self compileNow]; }
}

- (BOOL)compileNow {
    self.device = MTLCreateSystemDefaultDevice();
    self.queue = [self.device newCommandQueue];
    NSError *err = nil;
    id<MTLLibrary> lib = [self.device newLibraryWithSource:kShader options:nil error:&err];
    if (!lib) { NSLog(@"bloodynotch: shader: %@", err); return NO; }
    MTLRenderPipelineDescriptor *d = [[MTLRenderPipelineDescriptor alloc] init];
    d.vertexFunction = [lib newFunctionWithName:@"vs"];
    d.fragmentFunction = [lib newFunctionWithName:@"fs"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.colorAttachments[0].blendingEnabled = YES;
    d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorOne;
    d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
    d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
    self.pipeline = [self.device newRenderPipelineStateWithDescriptor:d error:&err];
    if (!self.pipeline) NSLog(@"bloodynotch: pipeline: %@", err);
    return self.pipeline != nil;
}

- (BOOL)prepare {
    if (![self compile]) return NO;
    if (self.panel) return YES;
    NSPanel *p = [[NSPanel alloc] initWithContentRect:notch_screen().frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                              backing:NSBackingStoreBuffered defer:NO];
    p.identifier = @"nt.overlay";
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.hasShadow = NO;
    p.ignoresMouseEvents = YES;
    p.hidesOnDeactivate = NO;
    p.canHide = NO;
    p.releasedWhenClosed = NO;
    p.animationBehavior = NSWindowAnimationBehaviorNone;
    p.level = NSStatusWindowLevel + 1;
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    CAMetalLayer *l = [CAMetalLayer layer];
    l.device = self.device;
    l.pixelFormat = MTLPixelFormatBGRA8Unorm;
    l.opaque = NO;
    l.colorspace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    p.contentView.layer = l;
    p.contentView.wantsLayer = YES;
    self.layer = l;
    self.panel = p;
    return YES;
}

- (id<MTLTexture>)textureFrom:(CGImageRef)img {
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:w height:h mipmapped:YES];
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> t = [self.device newTextureWithDescriptor:d];
    NSMutableData *px = [NSMutableData dataWithLength:w * h * 4];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px.mutableBytes, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), img);
    CGContextRelease(c);
    [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:px.bytes bytesPerRow:w * 4];
    id<MTLCommandBuffer> cb = [self.queue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    [blit generateMipmapsForTexture:t];
    [blit endEncoding];
    [cb commit];
    return t;
}

/// Draws every window as it is `t` seconds in.
- (void)drawAt:(double)t {
    NSUInteger stride = self.cols * self.rows * sizeof(Vertex);
    id<CAMetalDrawable> drawable = [self.layer nextDrawable];
    if (!drawable) return;
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> cb = [self.queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:self.pipeline];
    for (NTAct *act in self.acts.reverseObjectEnumerator) {
        double u = (t - act.wait) / self.seconds;
        // Not out of the notch yet, or already in it.
        if (self.backwards ? u <= 0 : u >= 1) continue;
        double at = (self.backwards ? 1 - MIN(1, u) : MAX(0, u)) * (double)(self.frames - 1);
        NSUInteger a = MIN((NSUInteger)at, self.frames - 1), b = MIN(a + 1, self.frames - 1);
        struct { float w, h, mix; uint32_t cols, rows; float pad; } uniforms = {
            (float)self.panel.frame.size.width, (float)self.panel.frame.size.height, (float)(at - (double)a), (uint32_t)self.cols, (uint32_t)self.rows, 0 };
        [e setVertexBuffer:act.vertices offset:a * stride atIndex:0];
        [e setVertexBuffer:act.vertices offset:b * stride atIndex:1];
        [e setVertexBytes:&uniforms length:sizeof uniforms atIndex:2];
        [e setFragmentTexture:act.texture atIndex:0];
        [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:self.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:self.indices indexBufferOffset:0];
    }
    [e endEncoding];
    [cb presentDrawable:drawable];
    [cb commit];
}

- (void)tick:(CADisplayLink *)link {
    if (!self.started) {
        // The first frame covers the real windows exactly; Blood puts those away on `cover`.
        self.started = YES;
        NSArray<NTAct *> *acts = self.acts;
        dispatch_apply(acts.count, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^(size_t i) {
            acts[i].texture = [self textureFrom:(__bridge CGImageRef)acts[i].picture];
            acts[i].picture = nil;
        });
        [self drawAt:0];
        self.covered = CACurrentMediaTime();
        push_event(@"cover");
        return;
    }
    if (!self.going) {
        // The picture holds still until Blood says `go`, or for a second if it never does.
        if (CACurrentMediaTime() - self.covered < 1) return;
        self.going = YES;
        self.began = CACurrentMediaTime();
    }
    double t = CACurrentMediaTime() - self.began;
    [self drawAt:t];
    if (t < self.longest + self.seconds) return;
    [link invalidate];
    self.link = nil;
    push_event(@"played");
    if (!self.backwards) [self hide];
}

- (void)go {
    if (!self.link || !self.started || self.going) return;
    self.going = YES;
    self.began = CACurrentMediaTime();
}

- (void)hide {
    if (self.link) return;
    [self.panel orderOut:nil];
    [self.acts removeAllObjects];
}

@end

static NTPlayer *g_player;

static void warm_player(void) {
    if (!g_player) g_player = [[NTPlayer alloc] init];
    NTPlayer *p = g_player;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [p compile]; });
}

/// Adds a window to the animation: `frames` meshes of `cols` x `rows` vertices over `seconds`, begun
/// `wait` seconds after the rest. All windows added in one go play together, the first one in front.
/// Sends `cover` once the first frame is up and `played` at the end. Played backwards, the last
/// frame stays until `nt_uncover`.
uint64_t nt_play(uint64_t wid, const float *mesh, size_t len, uint64_t cols, uint64_t rows, uint64_t frames, float seconds, float wait, uint64_t backwards) {
    if (cols < 2 || rows < 2 || frames < 2 || len != cols * rows * frames * 3) return 0;
    id img = g_shots[@(wid)];
    if (!img) return 0;
    if (!g_player) g_player = [[NTPlayer alloc] init];
    NTPlayer *p = g_player;
    if ((p.link && p.started) || ![p prepare]) return 0;
    NTAct *act = [[NTAct alloc] init];
    act.picture = img;
    act.wait = wait;
    act.vertices = [p.device newBufferWithBytes:mesh length:len * sizeof(float) options:MTLResourceStorageModeShared];
    if (p.link) {
        [p.acts addObject:act];
        p.longest = MAX(p.longest, wait);
        return 1;
    }
    NSScreen *screen = notch_screen();
    [p.panel setFrame:screen.frame display:NO];
    p.layer.contentsScale = screen.backingScaleFactor;
    p.layer.drawableSize = CGSizeMake(screen.frame.size.width * screen.backingScaleFactor, screen.frame.size.height * screen.backingScaleFactor);
    p.acts = [NSMutableArray arrayWithObject:act];
    p.longest = wait;
    p.cols = cols; p.rows = rows; p.frames = frames; p.seconds = seconds; p.backwards = backwards != 0;
    p.started = p.going = NO;
    NSMutableData *ix = [NSMutableData data];
    for (uint32_t y = 0; y + 1 < rows; y++) for (uint32_t x = 0; x + 1 < cols; x++) {
        uint32_t a = y * (uint32_t)cols + x, b = a + 1, c = a + (uint32_t)cols, d = c + 1;
        uint32_t six[6] = { a, b, c, b, d, c };
        [ix appendBytes:six length:sizeof six];
    }
    p.indexCount = ix.length / 4;
    p.indices = [p.device newBufferWithBytes:ix.bytes length:ix.length options:MTLResourceStorageModeShared];
    [p.panel orderFrontRegardless];
    p.link = [screen displayLinkWithTarget:p selector:@selector(tick:)];
    p.link.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    [p.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    return 1;
}

/// Removes the last frame of a backwards animation, once the real window is under it.
void nt_uncover(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [g_player hide]; });
}

// ---------------------------------------------------------------- chime, power, login

/// A short chime when a focus session ends.
void nt_chime(void) {
    NSSound *sound = [NSSound soundNamed:@"Glass"];
    if (!sound) sound = [NSSound soundNamed:@"Ping"];
    [sound play];
}

static NSString *g_power_last;

static NSString *power_json(void) {
    BOOL present = NO, charging = NO, plugged = NO;
    int pct = 0;
    CFTypeRef blob = IOPSCopyPowerSourcesInfo();
    CFArrayRef list = blob ? IOPSCopyPowerSourcesList(blob) : NULL;
    if (list && CFArrayGetCount(list) > 0) {
        NSDictionary *d = (__bridge NSDictionary *)IOPSGetPowerSourceDescription(blob, CFArrayGetValueAtIndex(list, 0));
        if ([d isKindOfClass:NSDictionary.class]) {
            double cur = [d[@kIOPSCurrentCapacityKey] doubleValue], mx = [d[@kIOPSMaxCapacityKey] doubleValue];
            if (mx > 0) pct = (int)lround(cur * 100.0 / mx);
            charging = [d[@kIOPSIsChargingKey] boolValue];
            plugged = [d[@kIOPSPowerSourceStateKey] isEqual:@kIOPSACPowerValue];
            present = [d[@kIOPSIsPresentKey] boolValue];
        }
    }
    if (list) CFRelease(list);
    if (blob) CFRelease(blob);
    return json_text(@{ @"present": @(present), @"pct": @(pct), @"charging": @(charging), @"plugged": @(plugged) });
}

static void check_power(void) {
    NSString *j = power_json();
    if (g_power_last && [j isEqual:g_power_last]) return;
    g_power_last = j;
    push_event([@"power:" stringByAppendingString:j]);
}

/// 1 when the app is registered to start at login.
int64_t nt_login_wanted(void) {
    if (@available(macOS 13.0, *)) return [SMAppService mainAppService].status == SMAppServiceStatusEnabled ? 1 : 0;
    return 0;
}

/// Registers or unregisters starting at login. Returns 1 on success.
uint64_t nt_login_at_start(uint64_t on) {
    if (@available(macOS 13.0, *)) {
        NSError *err = nil;
        BOOL ok = on ? [[SMAppService mainAppService] registerAndReturnError:&err] : [[SMAppService mainAppService] unregisterAndReturnError:&err];
        if (!ok) NSLog(@"bloodynotch: login item: %@", err.localizedDescription);
        return ok ? 1 : 0;
    }
    return 0;
}

// ---------------------------------------------------------------- pictures

static NSMutableDictionary<NSNumber *, NSData *> *g_pictures;

void keep_picture_bytes(uint64_t number, NSData *bytes) {
    if (!g_pictures) g_pictures = [NSMutableDictionary dictionary];
    g_pictures[@(number)] = bytes;
}

NSData *picture_bytes(uint64_t number) { return g_pictures[@(number)]; }

void keep_picture(uint64_t number, CGImageRef image, size_t side, BOOL fill) {
    NSMutableData *px = [NSMutableData dataWithLength:side * side * 4];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px.mutableBytes, side, side, 8, side * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    double w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    double k = (double)side / (fill ? MIN(w, h) : MAX(w, h));
    CGContextDrawImage(c, CGRectMake((side - w * k) / 2, (side - h * k) / 2, w * k, h * k), image);
    CGContextRelease(c);
    // Blood's kit takes colours that are not multiplied by their alpha.
    uint8_t *p = px.mutableBytes;
    for (size_t i = 0; i < px.length; i += 4) {
        uint8_t a = p[i + 3];
        if (a != 0 && a != 255) for (int j = 0; j < 3; j++) p[i + j] = (uint8_t)MIN(255, p[i + j] * 255 / a);
    }
    keep_picture_bytes(number, px);
}

/// Hands over a picture announced by `art:` or `thumb:` and forgets it. Returns 1 when `out` holds it.
uint64_t nt_picture(uint64_t number, uint8_t *out, size_t cap) {
    NSData *px = picture_bytes(number);
    if (px.length != cap) return 0;
    memcpy(out, px.bytes, cap);
    [g_pictures removeObjectForKey:@(number)];
    return 1;
}

// ---------------------------------------------------------------- resources and commands

NSString *resource_path(NSString *name) {
    NSString *path = [NSBundle.mainBundle pathForResource:name.stringByDeletingPathExtension ofType:name.pathExtension];
    if (path) return path;
    path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:name];
    if (path && [NSFileManager.defaultManager fileExistsAtPath:path]) return path;
    for (NSString *dir in @[ @"assets", @"native/now", @"build" ]) {
        path = [[NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:dir] stringByAppendingPathComponent:name];
        if ([NSFileManager.defaultManager fileExistsAtPath:path]) return path;
    }
    return name;
}

uint64_t nt_resource(const uint8_t *name, size_t len, uint8_t *out, size_t cap) { return copy_out(resource_path(text_in(name, len)), out, cap); }

/// Keeps the display awake while `on`.
static void keep_awake(BOOL on) {
    static IOPMAssertionID held = kIOPMNullAssertionID;
    if (on == (held != kIOPMNullAssertionID)) return;
    if (on) {
        if (IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep, kIOPMAssertionLevelOn, CFSTR("BloodyNotch keeps this Mac awake"), &held) != kIOReturnSuccess) held = kIOPMNullAssertionID;
    } else {
        IOPMAssertionRelease(held);
        held = kIOPMNullAssertionID;
    }
}

/// Which parts run, one bit each; the order is that of `apply` in main.blood.
static void run_parts(uint64_t bits) {
    media_run(bits & 1);
    sound_run(bits & 2, bits & 4);
    day_run(bits & 8, bits & 16);
    shelf_run(bits & 32);
    g_swipes = (bits & 64) != 0;
    g_hover = (bits & 128) != 0;
    if (staged()) return;
    pulse_run((bits & 256) != 0);
    lid_run((bits & 512) != 0);
    vital_run((bits & 1024) != 0);
    hand_run((bits & 2048) != 0);
    talk_key((bits & 4096) != 0);
}

/// "x,y,w,h" from the top centre of the screen, y down.
static NSRect box_from(NSString *text) {
    NSArray<NSString *> *n = [text componentsSeparatedByString:@","];
    if (n.count != 4) return NSZeroRect;
    NSRect s = notch_screen().frame;
    double x = n[0].doubleValue, y = n[1].doubleValue, w = n[2].doubleValue, h = n[3].doubleValue;
    return NSMakeRect(NSMidX(s) + x, NSMaxY(s) - y - h, w, h);
}

/// What a JSON list holds, nothing when it is anything else.
static NSArray *list_from(NSString *text) {
    id list = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    return [list isKindOfClass:NSArray.class] ? list : @[];
}

static NSDictionary *dict_from(NSString *text) {
    id d = [NSJSONSerialization JSONObjectWithData:[text dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    return [d isKindOfClass:NSDictionary.class] ? d : @{};
}

/// The terminal or app behind a window of `pid`, as JSON.
uint64_t nt_life_behind(uint64_t pid, uint8_t *out, size_t cap) {
    @autoreleasepool { return copy_out(json_text(pulse_behind((pid_t)pid)), out, cap); }
}

uint64_t nt_send(const uint8_t *cmd, size_t cmd_len, const uint8_t *arg, size_t arg_len) {
    @autoreleasepool {
        NSString *c = text_in(cmd, cmd_len), *a = text_in(arg, arg_len);
        // "number:path", for commands about one file.
        NSRange colon = [a rangeOfString:@":"];
        uint64_t number = strtoull(a.UTF8String, NULL, 10);
        NSString *path = colon.location == NSNotFound ? @"" : [a substringFromIndex:colon.location + 1];
        if ([c isEqual:@"run"]) run_parts(number);
        else if ([c isEqual:@"seek"]) return media_command([@"seek " stringByAppendingString:a]) ? 1 : 0;
        else if ([c isEqual:@"volume"]) sound_set_volume(a.doubleValue);
        else if ([c isEqual:@"output"]) sound_set_output((uint32_t)number);
        else if ([c isEqual:@"open"]) [NSWorkspace.sharedWorkspace openURL:[a hasPrefix:@"/"] ? [NSURL fileURLWithPath:a] : [NSURL URLWithString:a]];
        else if ([c isEqual:@"thumb"]) shelf_thumb(number, path);
        else if ([c isEqual:@"forget"]) shelf_forget(number);
        else if ([c isEqual:@"carry"]) shelf_carry(number, path);
        else if ([c isEqual:@"airdrop"]) shelf_airdrop(list_from(a));
        else if ([c isEqual:@"awake"]) keep_awake(number != 0);
        else if ([c isEqual:@"mirror"]) mirror_show(box_from(a));
        else if ([c isEqual:@"askday"]) day_ask([a isEqual:@"reminders"]);
        else if ([c isEqual:@"done"]) day_done(a);
        else if ([c isEqual:@"tasks"]) day_tasks();
        else if ([c isEqual:@"ransom"]) day_ransom(list_from(a));
        else if ([c isEqual:@"go"]) [g_player go];
        else if ([c isEqual:@"prime"]) prime();
        else if ([c isEqual:@"away"]) away_together(list_from(a));
        else if ([c isEqual:@"back"]) back_together(list_from(a));
        else if ([c isEqual:@"front"]) bring_forward((pid_t)number);
        else if ([c isEqual:@"names"]) pulse_names(a);
        else if ([c isEqual:@"agent"]) { NSDictionary *m = dict_from(a); if ([[m[@"to"] description] hasPrefix:@"hc:"]) herdr_do(m); else hermes_do(m); }
        else if ([c isEqual:@"hermes"]) { NSDictionary *m = dict_from(a); if (!staged()) hermes_run([m[@"on"] isEqual:@YES], m[@"far"], m[@"allow"]); }
        else if ([c isEqual:@"field"]) { NSRange bar = [a rangeOfString:@"|"]; field_show(bar.location == NSNotFound ? NSZeroRect : box_from([a substringToIndex:bar.location]), bar.location == NSNotFound ? @"" : [a substringFromIndex:bar.location + 1]); }
        else if ([c isEqual:@"draft"]) field_set(a);
        else if ([c isEqual:@"copy"]) { [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:a forType:NSPasteboardTypeString]; }
        else if ([c isEqual:@"ear"]) { if ([a isEqual:@"?"]) a = ear_languages().firstObject ?: @"en-US"; if (a.length) ear_open(a); else ear_close(); }
        else if ([c isEqual:@"tongues"]) push_event([@"tongues:" stringByAppendingString:json_text(ear_languages())]);
        else if ([c isEqual:@"shock"]) vital_shock((pid_t)number, path);
        else if ([c isEqual:@"watch"]) pulse_watch(list_from(a));
        else if ([c isEqual:@"drain"]) { if (!staged()) drain_run(number != 0); }
        else if ([c isEqual:@"quit"]) drain_stake((pid_t)number);
        else if ([c isEqual:@"tone"]) flat_tone();
        else if ([c isEqual:@"updates"]) { if (!staged()) update_run(number != 0); }
        else if ([c isEqual:@"look"]) update_look(number != 0);
        else if ([c isEqual:@"floor"]) find_floors(list_from(a));
        else if ([c isEqual:@"leaving"]) g_leaving = [NSMutableArray array];
        else if ([c isEqual:@"settle"]) settle();
        else if ([c isEqual:@"again"]) {
            NSDictionary *w = dict_from(a);
            return revive([w[@"path"] description], [w[@"link"] description], CGRectMake([w[@"x"] doubleValue], [w[@"y"] doubleValue], [w[@"w"] doubleValue], [w[@"h"] doubleValue]));
        }
        else return 0;
        return 1;
    }
}
