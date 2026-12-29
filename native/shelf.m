// The file shelf: files dropped on the notch, dragged out of it, and their previews.

#import "nt.h"
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>

static const size_t THUMB_SIDE = 128;
/// The room a dragged file has to reach before the notch opens for it, and the open panel's size.
static const CGFloat NEAR_X = 190, NEAR_Y = 90, PANEL_W = 640, PANEL_H = 180;

static BOOL g_shelf_on;
static NSInteger g_seen;       // the drag pasteboard as it was before this drag
static BOOL g_files;           // the drag under way carries files
static BOOL g_open_for_drop;
static uint64_t g_carried;     // number of the file leaving the shelf, 0 for none
static int g_side;             // what lies under the files: 0 nothing, 1 the shelf, 2 the agent

static NSString *support_dir(NSString *name) {
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:[@"Library/Application Support/BloodyNotch" stringByAppendingPathComponent:name]];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

// ---------------------------------------------------------------- dropping in

/// An invisible window over the notch that takes the files; the panel itself is drawn by Blood.
@interface NTCatcher : NSView <NSDraggingDestination>
@end

static NSPanel *g_catcher;

static void close_catcher(void) {
    if (!g_open_for_drop) return;
    g_open_for_drop = NO;
    [g_catcher orderOut:nil];
    push_event(@"drag:off");
}

@implementation NTCatcher

/// The left half is the shelf, the right half gives the files to an agent.
- (void)say:(id<NSDraggingInfo>)info {
    BOOL gift = info.draggingLocation.x > NSMidX(self.bounds);
    if (g_side == (gift ? 2 : 1)) return;
    g_side = gift ? 2 : 1;
    push_event(gift ? @"drag:gift" : @"drag:over");
}

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { [self say:info]; return NSDragOperationCopy; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { [self say:info]; return NSDragOperationCopy; }
- (void)draggingExited:(id<NSDraggingInfo>)info { (void)info; g_side = 0; push_event(@"drag:out"); }

- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    NSString *what = info.draggingLocation.x > NSMidX(self.bounds) ? @"gift:" : @"files:";
    g_side = 0;
    NSArray<NSURL *> *urls = [info.draggingPasteboard readObjectsForClasses:@[ NSURL.class ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }];
    NSMutableArray *paths = [NSMutableArray array];
    for (NSURL *u in urls) [paths addObject:u.path];
    if (paths.count) { push_event([what stringByAppendingString:json_text(paths)]); return YES; }
    // Photos, Mail and browsers promise a file and write it once they know where it goes.
    NSArray *promises = [info.draggingPasteboard readObjectsForClasses:@[ NSFilePromiseReceiver.class ] options:nil];
    NSURL *dir = [NSURL fileURLWithPath:support_dir(@"Shelf")];
    for (NSFilePromiseReceiver *p in promises)
        [p receivePromisedFilesAtDestination:dir options:@{} operationQueue:NSOperationQueue.mainQueue
                                      reader:^(NSURL *url, NSError *error) { if (!error) push_event([what stringByAppendingString:json_text(@[ url.path ])]); }];
    return promises.count > 0;
}

@end

static void open_catcher(void) {
    if (!g_catcher) {
        NSPanel *p = [[NSPanel alloc] initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        p.opaque = NO;
        // Drops fall through pixels that are fully clear.
        p.backgroundColor = [NSColor colorWithWhite:0 alpha:0.01];
        p.hasShadow = NO;
        p.hidesOnDeactivate = NO;
        p.releasedWhenClosed = NO;
        p.level = NSStatusWindowLevel + 4;
        NTCatcher *view = [[NTCatcher alloc] initWithFrame:NSZeroRect];
        [view registerForDraggedTypes:[@[ NSPasteboardTypeFileURL ] arrayByAddingObjectsFromArray:NSFilePromiseReceiver.readableDraggedTypes]];
        p.contentView = view;
        g_catcher = p;
    }
    NSRect s = notch_screen().frame;
    g_catcher.collectionBehavior = notch_panel().collectionBehavior;
    [g_catcher setFrame:NSMakeRect(NSMidX(s) - PANEL_W / 2, NSMaxY(s) - PANEL_H, PANEL_W, PANEL_H) display:NO];
    [g_catcher orderFrontRegardless];
    g_open_for_drop = YES;
    push_event(@"drag:on");
}

static void drag_moved(void) {
    if (!g_shelf_on || g_carried) return;
    NSPasteboard *pb = [NSPasteboard pasteboardWithName:NSPasteboardNameDrag];
    if (pb.changeCount != g_seen) {
        g_seen = pb.changeCount;
        g_files = [pb availableTypeFromArray:[@[ NSPasteboardTypeFileURL ] arrayByAddingObjectsFromArray:NSFilePromiseReceiver.readableDraggedTypes]] != nil;
    }
    if (!g_files) return;
    NSRect s = notch_screen().frame;
    NSPoint m = NSEvent.mouseLocation;
    CGFloat dx = fabs(m.x - NSMidX(s)), dy = NSMaxY(s) - m.y;
    if (!g_open_for_drop) { if (dx < NEAR_X && dy < NEAR_Y) open_catcher(); }
    else if (dx > PANEL_W / 2 + 30 || dy > PANEL_H + 40) close_catcher();
}

void shelf_run(BOOL on) {
    g_shelf_on = on;
    static id monitors[3];
    if (!on) { close_catcher(); return; }
    if (monitors[0]) return;
    monitors[0] = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown handler:^(NSEvent *e) {
        (void)e;
        g_seen = [NSPasteboard pasteboardWithName:NSPasteboardNameDrag].changeCount;
        g_files = NO;
    }];
    monitors[1] = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDragged handler:^(NSEvent *e) { (void)e; drag_moved(); }];
    monitors[2] = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskLeftMouseUp handler:^(NSEvent *e) {
        (void)e;
        g_files = NO;
        // The drop itself arrives just after the button goes up.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ close_catcher(); });
    }];
}

// ---------------------------------------------------------------- dragging out

static NSString *thumb_file(uint64_t number) { return [support_dir(@"Previews") stringByAppendingPathComponent:[NSString stringWithFormat:@"%llu.rgba", number]]; }

/// What travels with the pointer: the file's preview, or its icon when there is none.
static NSImage *likeness(uint64_t number, NSString *path) {
    NSData *px = [NSData dataWithContentsOfFile:thumb_file(number)];
    if (px.length != THUMB_SIDE * THUMB_SIDE * 4) return [NSWorkspace.sharedWorkspace iconForFile:path];
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef bytes = CGDataProviderCreateWithCFData((__bridge CFDataRef)px);
    CGImageRef img = CGImageCreate(THUMB_SIDE, THUMB_SIDE, 8, 32, THUMB_SIDE * 4, cs, (CGBitmapInfo)kCGImageAlphaLast, bytes, NULL, true, kCGRenderingIntentDefault);
    NSImage *out = [[NSImage alloc] initWithCGImage:img size:NSMakeSize(64, 64)];
    CGImageRelease(img);
    CGDataProviderRelease(bytes);
    CGColorSpaceRelease(cs);
    return out;
}

@interface NTSource : NSObject <NSDraggingSource>
@end

@implementation NTSource

- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)session;
    return context == NSDraggingContextOutsideApplication ? NSDragOperationCopy | NSDragOperationMove | NSDragOperationLink | NSDragOperationGeneric : NSDragOperationNone;
}

- (void)draggingSession:(NSDraggingSession *)session endedAtPoint:(NSPoint)point operation:(NSDragOperation)operation {
    (void)session; (void)point;
    if (operation != NSDragOperationNone) push_event([NSString stringWithFormat:@"carried:%llu", g_carried]);
    g_carried = 0;
    // The drag swallowed the release the panel is still waiting for.
    NSPanel *p = notch_panel();
    [NSApp postEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:[p convertPointFromScreen:NSEvent.mouseLocation] modifierFlags:0
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:p.windowNumber context:nil eventNumber:0 clickCount:1 pressure:0] atStart:NO];
}

@end

void shelf_carry(uint64_t number, NSString *path) {
    if (g_carried || !path.length) return;
    static NTSource *source;
    if (!source) source = [[NTSource alloc] init];
    NSView *view = notch_panel().contentView;
    NSPoint at = [view convertPoint:[view.window convertPointFromScreen:NSEvent.mouseLocation] fromView:nil];
    NSEvent *press = NSApp.currentEvent;
    if (press.type != NSEventTypeLeftMouseDragged || press.window != view.window)
        press = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged location:[view.window convertPointFromScreen:NSEvent.mouseLocation] modifierFlags:0
                                  timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:view.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:[NSURL fileURLWithPath:path]];
    [item setDraggingFrame:NSMakeRect(at.x - 32, at.y - 32, 64, 64) contents:likeness(number, path)];
    g_carried = number;
    [view beginDraggingSessionWithItems:@[ item ] event:press source:source];
}

void shelf_airdrop(NSArray<NSString *> *paths) {
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *p in paths) [urls addObject:[NSURL fileURLWithPath:p]];
    NSSharingService *air = [NSSharingService sharingServiceNamed:NSSharingServiceNameSendViaAirDrop];
    if (![air canPerformWithItems:urls]) return;
    [NSApp activateIgnoringOtherApps:YES];
    [air performWithItems:urls];
}

// ---------------------------------------------------------------- previews

/// Makes a preview once and keeps it: after a restart the file may be somewhere macOS guards, and
/// showing the shelf must not raise a permission question.
void shelf_thumb(uint64_t number, NSString *path) {
    NSData *kept = [NSData dataWithContentsOfFile:thumb_file(number)];
    if (kept.length == THUMB_SIDE * THUMB_SIDE * 4) {
        keep_picture_bytes(number, kept);
        push_event([NSString stringWithFormat:@"thumb:%llu", number]);
        return;
    }
    QLThumbnailGenerationRequest *r = [[QLThumbnailGenerationRequest alloc] initWithFileAtURL:[NSURL fileURLWithPath:path] size:CGSizeMake(THUMB_SIDE / 2, THUMB_SIDE / 2) scale:2
                                                                         representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
    [QLThumbnailGenerator.sharedGenerator generateBestRepresentationForRequest:r completionHandler:^(QLThumbnailRepresentation *t, NSError *error) {
        if (error || !t) return;   // the file's icon stands in
        CGImageRef img = CGImageRetain(t.CGImage);
        dispatch_async(dispatch_get_main_queue(), ^{
            keep_picture(number, img, THUMB_SIDE, NO);
            CGImageRelease(img);
            [picture_bytes(number) writeToFile:thumb_file(number) atomically:YES];
            push_event([NSString stringWithFormat:@"thumb:%llu", number]);
        });
    }];
}

void shelf_forget(uint64_t number) { [NSFileManager.defaultManager removeItemAtPath:thumb_file(number) error:nil]; }
