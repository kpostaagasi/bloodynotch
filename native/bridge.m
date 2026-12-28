// macOS bridge for BloodyNotch: everything Blood cannot reach by itself.
// Other apps' windows (Accessibility), window snapshots (ScreenCaptureKit), global keys,
// and the full-screen overlay that plays the mesh animation Blood computes.
//
// Threading: every exported function runs on the main thread, which is also Blood's UI thread.
// Events travel to Blood through a queue plus one byte on a pipe that Blood's runner watches.

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <Carbon/Carbon.h>
#import <CoreServices/CoreServices.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <IOKit/hidsystem/ev_keymap.h>
#import <ServiceManagement/ServiceManagement.h>
#include <fcntl.h>
#include <unistd.h>

// Private but long-stable: maps an Accessibility window to its window-server id.
extern AXError _AXUIElementGetWindow(AXUIElementRef element, CGWindowID *out);

// ---------------------------------------------------------------- event queue

static int g_pipe[2] = { -1, -1 };
static NSMutableArray<NSString *> *g_events;

static void push_event(NSString *event) {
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

static NSString *json_text(id object) {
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

/// The screen the notch lives on: the one under the pointer, so the hole follows the user
/// across displays. Falls back to a notched screen, then the main one.
static NSScreen *notch_screen(void) {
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

enum { KEY_SWALLOW = 100, KEY_ESC = 101, KEY_ALL = 103 };
static EventHotKeyRef g_swallow_key;
static EventHotKeyRef g_crunch_key;
static EventHotKeyRef g_picker_keys[10];

static OSStatus on_key(EventHandlerCallRef next, EventRef event, void *ctx) {
    (void)next; (void)ctx;
    EventHotKeyID hk;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof hk, NULL, &hk) != noErr) return eventNotHandledErr;
    if (hk.signature != 'KDLK') return eventNotHandledErr;
    if (hk.id == KEY_SWALLOW) push_event(@"key");
    else if (hk.id == KEY_ALL) push_event(@"all");
    else if (hk.id == KEY_ESC) push_event(@"esc");
    else push_event([NSString stringWithFormat:@"digit:%u", hk.id]);
    return noErr;
}

/// While the picker is up, 1-9 and Esc go to it without taking focus from the user's app.
void nt_picker_keys(uint64_t on) {
    static const UInt32 codes[9] = { kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9 };
    for (int i = 0; i < 10; i++) {
        if (on && !g_picker_keys[i]) {
            EventHotKeyID hk = { 'KDLK', i < 9 ? (UInt32)(i + 1) : KEY_ESC };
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

static CGRect g_hot;      // bottom-left coordinates, as NSEvent reports them
static BOOL g_inside;

static void check_pointer(void) {
    BOOL inside = CGRectContainsPoint(g_hot, NSEvent.mouseLocation);
    if (inside == g_inside) return;
    g_inside = inside;
    push_event(inside ? @"enter" : @"leave");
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

static id<NSObject> g_monitors[2];
static NSScreen *g_screen_seen;

/// Announces a change of screen under the pointer, so the app can move the panel over.
static void check_screen(void) {
    NSScreen *s = notch_screen();
    if (s != g_screen_seen) {
        g_screen_seen = s;
        push_event(@"screen");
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
    EventHotKeyID one = { 'KDLK', KEY_SWALLOW };
    EventHotKeyID all = { 'KDLK', KEY_ALL };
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

/// Starts the bridge. Returns the descriptor that becomes readable when events are waiting, or -1.
int32_t nt_start(void) {
    if (g_pipe[0] >= 0) return g_pipe[0];
    if (pipe(g_pipe) != 0) return -1;
    for (int i = 0; i < 2; i++) fcntl(g_pipe[i], F_SETFL, O_NONBLOCK);
    g_events = [NSMutableArray array];

    EventTypeSpec spec = { kEventClassKeyboard, kEventHotKeyPressed };
    InstallEventHandler(GetApplicationEventTarget(), on_key, 1, &spec, NULL, NULL);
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

    NSEventMask mask = NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged;
    g_monitors[0] = [NSEvent addGlobalMonitorForEventsMatchingMask:mask handler:^(NSEvent *e) { (void)e; check_pointer(); check_screen(); }];
    g_monitors[1] = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *e) { check_pointer(); check_screen(); return e; }];

    NSNotificationCenter *nc = NSWorkspace.sharedWorkspace.notificationCenter;
    void (^app_event)(NSNotification *) = ^(NSNotification *n) {
        NSRunningApplication *app = n.userInfo[NSWorkspaceApplicationKey];
        if (app.bundleIdentifier) push_event([@"app:" stringByAppendingString:app.bundleIdentifier]);
    };
    [nc addObserverForName:NSWorkspaceDidLaunchApplicationNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:app_event];
    [nc addObserverForName:NSWorkspaceDidActivateApplicationNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:app_event];
    [nc addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { (void)n; push_event(@"wake"); }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *n) { (void)n; push_event(@"screen"); }];
    // Music: the system players announce every change on the distributed notification center.
    NSDistributedNotificationCenter *dnc = NSDistributedNotificationCenter.defaultCenter;
    void (^music)(NSNotification *) = ^(NSNotification *n) {
        NSDictionary *u = [n.userInfo isKindOfClass:NSDictionary.class] ? n.userInfo : @{};
        NSString *state = [u[@"Player State"] isKindOfClass:NSString.class] ? u[@"Player State"] : @"";
        if (state.length == 0) return;
        NSString *name = [u[@"Name"] isKindOfClass:NSString.class] ? u[@"Name"] : @"";
        NSString *artist = [u[@"Artist"] isKindOfClass:NSString.class] ? u[@"Artist"] : @"";
        NSString *who = [n.name hasPrefix:@"com.spotify"] ? @"Spotify" : @"Music";
        NSDictionary *d = @{ @"playing": @([state isEqualToString:@"Playing"]), @"title": name, @"artist": artist, @"app": who };
        push_event([@"music:" stringByAppendingString:json_text(d)]);
    };
    for (NSString *note in @[ @"com.apple.iTunes.playerInfo", @"com.apple.Music.playerInfo", @"com.spotify.client.PlaybackStateChanged" ])
        [dnc addObserverForName:note object:nil queue:NSOperationQueue.mainQueue usingBlock:music];

    // Battery: the system tells us whenever the power source changes.
    CFRunLoopSourceRef power = IOPSNotificationCreateRunLoopSource(power_changed, NULL);
    if (power) { CFRunLoopAddSource(CFRunLoopGetMain(), power, kCFRunLoopCommonModes); CFRelease(power); }
    check_power();
    return g_pipe[0];
}

static NSPanel *notch_panel(void) {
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
void nt_panel_clicks(uint64_t on) { notch_panel().ignoresMouseEvents = on == 0; }

// ---------------------------------------------------------------- permissions

/// Bit 0: Accessibility. Bit 1: Screen Recording.
uint64_t nt_permissions(void) {
    return (AXIsProcessTrusted() ? 1u : 0u) | (CGPreflightScreenCaptureAccess() ? 2u : 0u);
}

/// Asks for permission `which` (same bits) and opens its System Settings page.
void nt_ask_permission(uint64_t which) {
    NSString *pane = nil;
    if (which == 1) {
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{ (__bridge id)kAXTrustedCheckOptionPrompt : @YES });
        pane = @"Privacy_Accessibility";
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
        CGRect f = ax_frame(w);
        NSString *title = ax_get(w, kAXTitleAttribute);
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
            AXUIElementRef ax = AXUIElementCreateApplication(pid);
            AXUIElementSetMessagingTimeout(ax, 0.25f);
            id found = nil;
            for (id aw in ax_get(ax, kAXWindowsAttribute)) {
                CGWindowID other = 0;
                if (_AXUIElementGetWindow((__bridge AXUIElementRef)aw, &other) == kAXErrorSuccess && other == wid) { found = aw; break; }
            }
            CFRelease(ax);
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
    AXError err = AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute, &v);
    if (v) { BOOL min = CFBooleanGetValue(v); CFRelease(v); if (min) return 1; }
    if (err == kAXErrorInvalidUIElement) return 0;
    pid_t pid = 0;
    AXUIElementGetPid(w, &pid);
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    if (!app) return 0;
    return app.hidden ? 1 : 2;
}

/// Puts the window away without closing it. An app with one window is hidden, which is instant;
/// otherwise the window is parked in the screen corner and minimized, so the Dock's own
/// animation stays out of sight.
uint64_t nt_put_away(uint64_t wid) {
    AXUIElementRef w = window_ref(wid);
    if (!w) return 0;
    pid_t pid = 0;
    AXUIElementGetPid(w, &pid);
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    AXUIElementRef ax = AXUIElementCreateApplication(pid);
    NSUInteger visible = 0;
    for (id other in standard_windows(ax)) if (!ax_true((__bridge AXUIElementRef)other, kAXMinimizedAttribute)) visible++;
    CFRelease(ax);
    if (visible <= 1) {
        // `hide` often answers NO and hides anyway; `nt_window_state` tells the truth afterwards.
        [app hide];
        [g_app_hidden addObject:@(wid)];
        return 1;
    }
    NSRect s = NSScreen.screens.firstObject.frame;
    CGPoint corner = { s.size.width - 2, s.size.height - 2 };
    CGRect before = ax_frame(w);
    AXValueRef v = AXValueCreate(kAXValueTypeCGPoint, &corner);
    AXUIElementSetAttributeValue(w, kAXPositionAttribute, v);
    CFRelease(v);
    if (AXUIElementSetAttributeValue(w, kAXMinimizedAttribute, kCFBooleanTrue) == kAXErrorSuccess) return 1;
    v = AXValueCreate(kAXValueTypeCGPoint, &before.origin);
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
    AXValueRef pv = AXValueCreate(kAXValueTypeCGPoint, &p), sv = AXValueCreate(kAXValueTypeCGSize, &s);
    if ([g_app_hidden containsObject:@(wid)]) [app unhide];
    AXUIElementSetAttributeValue(w, kAXPositionAttribute, pv);
    AXUIElementSetAttributeValue(w, kAXMinimizedAttribute, kCFBooleanFalse);
    AXUIElementSetAttributeValue(w, kAXPositionAttribute, pv);
    AXUIElementSetAttributeValue(w, kAXSizeAttribute, sv);
    AXUIElementPerformAction(w, kAXRaiseAction);
    CFRelease(pv);
    CFRelease(sv);
    [app activateWithOptions:0];
    // Activation from a background app can be declined; Accessibility is allowed to insist.
    AXUIElementRef ax = AXUIElementCreateApplication(pid);
    AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute, kCFBooleanTrue);
    CFRelease(ax);
    [g_app_hidden removeObject:@(wid)];
    [g_windows removeObjectForKey:@(wid)];
    return 1;
}

/// Opens the app (and its document, when known) for a window that no longer exists.
void nt_reopen(const uint8_t *path, size_t path_len, const uint8_t *link, size_t link_len) {
    NSURL *app = [NSURL fileURLWithPath:text_in(path, path_len)];
    NSString *l = text_in(link, link_len);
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

/// Photographs the window, then sends `shot:<wid>`.
void nt_snapshot(uint64_t wid, const uint8_t *path, size_t path_len, float w, float h) {
    if (!g_shots) g_shots = [NSMutableDictionary dictionary];
    NSString *app_path = text_in(path, path_len);
    void (^done)(CGImageRef) = ^(CGImageRef img) {
        id shot = img ? (__bridge id)img : CFBridgingRelease(stand_in(app_path, CGSizeMake(w, h)));
        dispatch_async(dispatch_get_main_queue(), ^{
            g_shots[@(wid)] = shot;
            push_event([NSString stringWithFormat:@"shot:%llu", wid]);
        });
    };
    if (!CGPreflightScreenCaptureAccess()) { done(NULL); return; }
    [SCShareableContent getShareableContentExcludingDesktopWindows:YES onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *content, NSError *error) {
        SCWindow *target = nil;
        if (!error) for (SCWindow *x in content.windows) if (x.windowID == wid) target = x;
        if (!target) { done(NULL); return; }
        SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:target];
        SCStreamConfiguration *cfg = [[SCStreamConfiguration alloc] init];
        cfg.width = (size_t)(filter.contentRect.size.width * filter.pointPixelScale);
        cfg.height = (size_t)(filter.contentRect.size.height * filter.pointPixelScale);
        cfg.showsCursor = NO;
        cfg.ignoreShadowsSingleWindow = YES;
        [SCScreenshotManager captureImageWithFilter:filter configuration:cfg completionHandler:^(CGImageRef img, NSError *e) { done(e ? NULL : img); }];
    }];
}

void nt_forget_snapshot(uint64_t wid) { [g_shots removeObjectForKey:@(wid)]; }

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
     // Light falling in reddens before it goes dark.
     "  float k = saturate(in.shade); float3 tint = float3(1, 0.35 + 0.65 * k, 0.1 + 0.9 * k);\n"
     "  float3 rgb = c.rgb * mix(tint, float3(1), k) * (0.15 + 0.85 * k);\n"
     "  return float4(rgb, c.a); }\n";

@interface KDPlayer : NSObject
@property (nonatomic, strong) NSPanel *panel;
@property (nonatomic, strong) CAMetalLayer *layer;
@property (nonatomic, strong) id<MTLDevice> device;
@property (nonatomic, strong) id<MTLCommandQueue> queue;
@property (nonatomic, strong) id<MTLRenderPipelineState> pipeline;
@property (nonatomic, strong) id<MTLBuffer> vertices;
@property (nonatomic, strong) id<MTLBuffer> indices;
@property (nonatomic, strong) id<MTLTexture> texture;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic, assign) NSUInteger cols, rows, frames, indexCount;
@property (nonatomic, assign) double seconds, began;
@property (nonatomic, assign) BOOL backwards, started;
@end

@implementation KDPlayer

- (BOOL)prepare {
    if (self.pipeline) return YES;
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
    if (!self.pipeline) { NSLog(@"bloodynotch: pipeline: %@", err); return NO; }

    NSPanel *p = [[NSPanel alloc] initWithContentRect:notch_screen().frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                              backing:NSBackingStoreBuffered defer:NO];
    p.identifier = @"kd.overlay";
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

- (void)drawAt:(double)progress {
    double at = (self.backwards ? 1 - progress : progress) * (double)(self.frames - 1);
    NSUInteger a = MIN((NSUInteger)at, self.frames - 1), b = MIN(a + 1, self.frames - 1);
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
    struct { float w, h, mix; uint32_t cols, rows; float pad; } u = {
        (float)self.panel.frame.size.width, (float)self.panel.frame.size.height, (float)(at - (double)a), (uint32_t)self.cols, (uint32_t)self.rows, 0 };
    [e setRenderPipelineState:self.pipeline];
    [e setVertexBuffer:self.vertices offset:a * stride atIndex:0];
    [e setVertexBuffer:self.vertices offset:b * stride atIndex:1];
    [e setVertexBytes:&u length:sizeof u atIndex:2];
    [e setFragmentTexture:self.texture atIndex:0];
    [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:self.indexCount indexType:MTLIndexTypeUInt32 indexBuffer:self.indices indexBufferOffset:0];
    [e endEncoding];
    [cb presentDrawable:drawable];
    [cb commit];
}

- (void)tick:(CADisplayLink *)link {
    if (!self.started) {
        // The first frame covers the real window exactly; Blood puts that window away on `cover`.
        self.started = YES;
        [self drawAt:0];
        self.began = CACurrentMediaTime() + 0.05;
        push_event(@"cover");
        return;
    }
    double t = MAX(0, (CACurrentMediaTime() - self.began) / self.seconds);
    [self drawAt:MIN(1, t)];
    if (t < 1) return;
    [link invalidate];
    self.link = nil;
    push_event(@"played");
    if (!self.backwards) [self hide];
}

- (void)hide {
    if (self.link) return;
    [self.panel orderOut:nil];
    self.texture = nil;
    self.vertices = nil;
}

@end

static KDPlayer *g_player;

/// Plays `frames` meshes of `cols` x `rows` vertices over `seconds`. Sends `cover` once the first
/// frame is up and `played` at the end. Played backwards, the last frame stays until `nt_uncover`.
uint64_t nt_play(uint64_t wid, const float *mesh, size_t len, uint64_t cols, uint64_t rows, uint64_t frames, float seconds, uint64_t backwards) {
    if (cols < 2 || rows < 2 || frames < 2 || len != cols * rows * frames * 3) return 0;
    CGImageRef img = (__bridge CGImageRef)g_shots[@(wid)];
    if (!img) return 0;
    if (!g_player) g_player = [[KDPlayer alloc] init];
    KDPlayer *p = g_player;
    if (p.link || ![p prepare]) return 0;
    NSScreen *screen = notch_screen();
    [p.panel setFrame:screen.frame display:NO];
    p.layer.contentsScale = screen.backingScaleFactor;
    p.layer.drawableSize = CGSizeMake(screen.frame.size.width * screen.backingScaleFactor, screen.frame.size.height * screen.backingScaleFactor);
    p.texture = [p textureFrom:img];
    p.vertices = [p.device newBufferWithBytes:mesh length:len * sizeof(float) options:MTLResourceStorageModeShared];
    p.cols = cols; p.rows = rows; p.frames = frames; p.seconds = seconds; p.backwards = backwards != 0; p.started = NO;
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

// ---------------------------------------------------------------- music keys, chime, power, login

/// Posts a media key (0 play/pause, 1 next, 2 previous) to whatever app is playing.
void nt_media(uint64_t cmd) {
    int key = cmd == 1 ? NX_KEYTYPE_NEXT : cmd == 2 ? NX_KEYTYPE_PREVIOUS : NX_KEYTYPE_PLAY;
    for (int down = 1; down >= 0; down--) {
        NSEvent *e = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint modifierFlags:0xa00 timestamp:0 windowNumber:0 context:nil subtype:8
                                           data1:((key << 16) | ((down ? 0xa : 0xb) << 8)) data2:-1];
        CGEventPost(kCGHIDEventTap, e.CGEvent);
    }
}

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
