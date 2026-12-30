// A window carried to the notch by hand. It is only watched while a button is down and a window moves
// with the pointer; let go over the notch, it is swallowed like with the shortcut.

#import "nt.h"

/// How far around the notch it opens its mouth, in points.
static const CGFloat REACH_X = 70, REACH_Y = 34;
/// A window has to be carried this far to count as carried.
static const CGFloat MOVED = 24;

static id g_monitor;
static BOOL g_held, g_searched, g_near;
static NSPoint g_down;
static CGWindowID g_wid;
static CGRect g_home;                   // where it was picked up, y down
static CFAbsoluteTime g_dropped;

static CGFloat top(void) { return NSMaxY(NSScreen.screens.firstObject.frame); }

/// The ordinary window under `at`, frontmost first.
static CGWindowID window_under(NSPoint at, CGRect *frame) {
    CGPoint p = CGPointMake(at.x, top() - at.y);
    for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID))) {
        CGRect r;
        if ([w[(id)kCGWindowLayer] intValue] != 0 || [w[(id)kCGWindowOwnerPID] intValue] == getpid()) continue;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r) || !CGRectContainsPoint(r, p)) continue;
        *frame = r;
        return [w[(id)kCGWindowNumber] unsignedIntValue];
    }
    return 0;
}

static BOOL frame_now(CGWindowID wid, CGRect *frame) {
    const void *one[1] = { (void *)(uintptr_t)wid };
    CFArrayRef ids = CFArrayCreate(NULL, one, 1, NULL);
    NSArray *found = CFBridgingRelease(CGWindowListCreateDescriptionFromArray(ids));
    CFRelease(ids);
    return found.count && CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)found[0][(id)kCGWindowBounds], frame);
}

/// The notch with some room around it, in screen coordinates.
static NSRect mouth(void) {
    NSScreen *s = notch_screen();
    CGFloat h = MAX(s.safeAreaInsets.top, 24), w = s.safeAreaInsets.top > 0 ? NSWidth(s.frame) - NSWidth(s.auxiliaryTopLeftArea) - NSWidth(s.auxiliaryTopRightArea) : 185;
    return NSMakeRect(NSMidX(s.frame) - w / 2 - REACH_X, NSMaxY(s.frame) - h - REACH_Y, w + 2 * REACH_X, h + REACH_Y + 2);
}

/// Whether the window has been carried from `a` to `b`. One that is resized by its left or top edge moves
/// as well, but its other edges stay where they are.
static BOOL carried(CGRect a, CGRect b) {
    if (hypot(b.origin.x - a.origin.x, b.origin.y - a.origin.y) < MOVED) return NO;
    BOOL same = fabs(b.size.width - a.size.width) < 2 && fabs(b.size.height - a.size.height) < 2;
    BOOL left = fabs(b.origin.x - a.origin.x) < 2 || fabs(CGRectGetMaxX(b) - CGRectGetMaxX(a)) < 2;
    BOOL up = fabs(b.origin.y - a.origin.y) < 2 || fabs(CGRectGetMaxY(b) - CGRectGetMaxY(a)) < 2;
    return same || !left || !up;
}

static void near_now(BOOL near) {
    if (near == g_near) return;
    g_near = near;
    push_event(near ? @"hand:near" : @"hand:far");
}

static void moved(void) {
    NSPoint at = NSEvent.mouseLocation;
    if (!g_held) return;
    if (!g_searched) {
        if (hypot(at.x - g_down.x, at.y - g_down.y) < 4) return;
        g_searched = YES;
        g_wid = window_under(g_down, &g_home);
    }
    if (!g_wid) return;
    if (!NSPointInRect(at, mouth())) { near_now(NO); return; }
    if (g_near) return;
    // Text, sliders and files are dragged as well. Only a window that has come along is meant.
    CGRect now;
    if (frame_now(g_wid, &now) && carried(g_home, now)) near_now(YES);
}

static void hear(NSEvent *e) {
    if (e.type == NSEventTypeLeftMouseDown) {
        g_held = YES;
        g_searched = NO;
        g_wid = 0;
        g_down = NSEvent.mouseLocation;
    } else if (e.type == NSEventTypeLeftMouseDragged) {
        moved();
    } else if (g_held) {        // macOS may tell of one release twice
        BOOL fed = g_near && NSPointInRect(NSEvent.mouseLocation, mouth());
        g_held = g_near = NO;
        if (g_wid) push_event(fed ? @"hand:drop" : @"hand:far");
        if (fed) g_dropped = CFAbsoluteTimeGetCurrent(); else g_wid = 0;
    }
}

void hand_run(BOOL on) {
    if (on == (g_monitor != nil)) return;
    if (!on) { [NSEvent removeMonitor:g_monitor]; g_monitor = nil; g_held = NO; near_now(NO); return; }
    g_monitor = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp handler:^(NSEvent *e) { hear(e); }];
}

/// Where a window that was just fed by hand was picked up. macOS may have stretched it over the screen
/// in the meantime, because it was let go at the edge.
BOOL hand_home(CGWindowID wid, CGRect *frame) {
    if (!wid || wid != g_wid || CFAbsoluteTimeGetCurrent() - g_dropped > 4) return NO;
    *frame = g_home;
    return YES;
}
