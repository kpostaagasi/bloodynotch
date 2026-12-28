// Now playing. The question is answered by `now/`, which runs inside Apple's perl; without it the
// Music app and Spotify still announce their tracks by themselves.

#import "nt.h"
#import <IOKit/hidsystem/ev_keymap.h>
#import <ImageIO/ImageIO.h>
#include <fcntl.h>

static const size_t ART_SIDE = 256;

static BOOL g_wanted;
static NSTask *g_task;
static NSFileHandle *g_commands;
static NSMutableData *g_unread;
static unsigned g_failures;
static NSMutableDictionary *g_track;   // the last report, as Blood's Track
static NSData *g_art_data;
static uint64_t g_art;                 // number of the cover on show, 0 for none
static uint64_t g_art_seen;
static unsigned g_art_turn;

static void send_track(void) {
    if (!g_track) return;
    g_track[@"art"] = @(g_art);
    push_event([@"now:" stringByAppendingString:json_text(g_track)]);
}

static void take_art(NSString *base64) {
    unsigned turn = ++g_art_turn;
    NSData *data = [[NSData alloc] initWithBase64EncodedString:base64 options:0];
    if (data.length == 0) {
        // Players clear the cover for a moment on every change; only a lasting absence counts.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 1200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (turn != g_art_turn || g_art == 0) return;
            g_art = 0;
            g_art_data = nil;
            send_track();
        });
        return;
    }
    if (g_art && [data isEqual:g_art_data]) return;
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src) return;
    CGImageRef img = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{
        (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES, (id)kCGImageSourceThumbnailMaxPixelSize : @(ART_SIDE * 2) });
    CFRelease(src);
    if (!img) return;
    keep_picture(0, img, ART_SIDE, YES);
    CGImageRelease(img);
    g_art_data = data;
    g_art = ++g_art_seen;
    push_event([NSString stringWithFormat:@"art:%llu", g_art]);
    send_track();
}

static void take_track(NSDictionary *d) {
    NSString *bundle = d[@"bundle"];
    NSURL *app = bundle.length ? [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:bundle] : nil;
    g_track = [@{
        @"playing" : d[@"playing"], @"title" : d[@"title"], @"artist" : d[@"artist"], @"length" : d[@"length"], @"at" : d[@"at"], @"stamp" : d[@"stamp"],
        @"app" : app ? [NSFileManager.defaultManager displayNameAtPath:app.path].stringByDeletingPathExtension : @"", @"path" : app.path ?: @"",
    } mutableCopy];
    send_track();
}

static void take_output(NSData *data) {
    [g_unread appendData:data];
    for (;;) {
        NSRange end = [g_unread rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, g_unread.length)];
        if (end.location == NSNotFound) return;
        NSDictionary *d = [NSJSONSerialization JSONObjectWithData:[g_unread subdataWithRange:NSMakeRange(0, end.location)] options:0 error:nil];
        [g_unread replaceBytesInRange:NSMakeRange(0, end.location + 1) withBytes:NULL length:0];
        if (![d isKindOfClass:NSDictionary.class]) continue;
        g_failures = 0;
        if (d[@"art"]) take_art(d[@"art"]);
        else if (d[@"title"]) take_track(d);
    }
}

/// Music and Spotify announce every change on the distributed notification center.
static void listen_to_players(void) {
    static BOOL listening;
    if (listening) return;
    listening = YES;
    void (^heard)(NSNotification *) = ^(NSNotification *n) {
        NSDictionary *u = n.userInfo;
        NSString *state = u[@"Player State"];
        if (!g_wanted || g_task || ![state isKindOfClass:NSString.class]) return;
        BOOL spotify = [n.name hasPrefix:@"com.spotify"];
        double length = [u[spotify ? @"Duration" : @"Total Time"] doubleValue] / 1000;
        take_track(@{
            @"playing" : @([state isEqual:@"Playing"]), @"title" : u[@"Name"] ?: @"", @"artist" : u[@"Artist"] ?: @"", @"length" : @(length),
            @"at" : @([u[@"Playback Position"] doubleValue]), @"stamp" : @((long long)(NSDate.date.timeIntervalSince1970 * 1000)),
            @"bundle" : spotify ? @"com.spotify.client" : @"com.apple.Music",
        });
    };
    for (NSString *name in @[ @"com.apple.Music.playerInfo", @"com.spotify.client.PlaybackStateChanged" ])
        [NSDistributedNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:heard];
}

static void start_helper(void) {
    NSString *script = resource_path(@"now.pl"), *library = resource_path(@"now.dylib");
    if (![NSFileManager.defaultManager fileExistsAtPath:library]) { listen_to_players(); return; }
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/perl"];
    task.arguments = @[ script, library ];
    NSPipe *in = [NSPipe pipe], *out = [NSPipe pipe];
    task.standardInput = in;
    task.standardOutput = out;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    out.fileHandleForReading.readabilityHandler = ^(NSFileHandle *h) {
        NSData *data = h.availableData;
        if (data.length == 0) { h.readabilityHandler = nil; return; }
        dispatch_async(dispatch_get_main_queue(), ^{ if (g_task == task) take_output(data); });
    };
    task.terminationHandler = ^(NSTask *t) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (g_task != t) return;
            g_task = nil;
            g_commands = nil;
            if (!g_wanted) return;
            // It should never end by itself. Try a few times, then settle for the two big players.
            if (++g_failures > 4) { listen_to_players(); return; }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)g_failures * 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (g_wanted && !g_task) start_helper(); });
        });
    };
    g_unread = [NSMutableData data];
    // Writing to a helper that has just ended must fail quietly instead of ending the app.
    fcntl(in.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1);
    if (![task launchAndReturnError:nil]) { listen_to_players(); return; }
    g_task = task;
    g_commands = in.fileHandleForWriting;
}

void media_run(BOOL on) {
    if (on == g_wanted) return;
    g_wanted = on;
    if (on) { g_failures = 0; start_helper(); return; }
    NSTask *task = g_task;
    g_task = nil;
    [g_commands closeAndReturnError:nil];   // the helper ends when its input does
    g_commands = nil;
    g_track = nil;
    g_art = 0;
    g_art_data = nil;
    if (task.running) [task terminate];
}

BOOL media_command(NSString *line) {
    if (!g_commands) return NO;
    return [g_commands writeData:[[line stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding] error:nil];
}

/// 0 play/pause, 1 next, 2 previous, for whatever app is playing.
void nt_media(uint64_t cmd) {
    if (media_command(cmd == 1 ? @"next" : cmd == 2 ? @"previous" : @"toggle")) return;
    int key = cmd == 1 ? NX_KEYTYPE_NEXT : cmd == 2 ? NX_KEYTYPE_PREVIOUS : NX_KEYTYPE_PLAY;
    for (int down = 1; down >= 0; down--) {
        NSEvent *e = [NSEvent otherEventWithType:NSEventTypeSystemDefined location:NSZeroPoint modifierFlags:0xa00 timestamp:0 windowNumber:0 context:nil subtype:8
                                           data1:((key << 16) | ((down ? 0xa : 0xb) << 8)) data2:-1];
        CGEventPost(kCGHIDEventTap, e.CGEvent);
    }
}
