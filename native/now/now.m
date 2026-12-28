// What the Mac is playing, whichever app plays it.
//
// macOS answers this question only to its own programs, and /usr/bin/perl is one. `now.pl` loads
// this library there. It prints one JSON object per line whenever something changes, takes
// commands on stdin ("toggle", "next", "previous", "seek 12.5") and ends when stdin closes, so it
// never outlives the app that started it.

#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>
#include <unistd.h>

typedef void (*RegisterFn)(dispatch_queue_t);
typedef void (*InfoFn)(dispatch_queue_t, void (^)(CFDictionaryRef));
typedef void (*PlayingFn)(dispatch_queue_t, void (^)(Boolean));
typedef void (*ClientFn)(dispatch_queue_t, void (^)(id));
typedef NSString *(*ClientTextFn)(id);
typedef Boolean (*CommandFn)(uint32_t, CFDictionaryRef);
typedef void (*SeekFn)(double);

enum { COMMAND_TOGGLE = 2, COMMAND_NEXT = 4, COMMAND_PREVIOUS = 5 };

static InfoFn get_info;
static PlayingFn get_playing;
static ClientFn get_client;
static ClientTextFn client_bundle, client_parent;
static CommandFn send_command;
static SeekFn set_position;
static NSData *g_art;
static NSString *g_last;

static void print_line(NSDictionary *d) {
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:d options:0 error:nil] mutableCopy];
    if (!line) return;
    [line appendBytes:"\n" length:1];
    fwrite(line.bytes, 1, line.length, stdout);
    fflush(stdout);
}

static NSString *text(NSDictionary *info, NSString *key) {
    id v = info[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:key]];
    return [v isKindOfClass:NSString.class] ? v : @"";
}

static double number(NSDictionary *info, NSString *key) {
    id v = info[[@"kMRMediaRemoteNowPlayingInfo" stringByAppendingString:key]];
    double x = [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0;
    return isfinite(x) ? x : 0;
}

static void report(void) {
    dispatch_queue_t q = dispatch_get_main_queue();
    get_info(q, ^(CFDictionaryRef raw) {
        NSDictionary *info = [(__bridge NSDictionary *)raw copy] ?: @{};
        get_playing(q, ^(Boolean playing) {
            void (^finish)(NSString *) = ^(NSString *bundle) {
                id when = info[@"kMRMediaRemoteNowPlayingInfoTimestamp"];
                double stamp = [when isKindOfClass:NSDate.class] ? [when timeIntervalSince1970] : NSDate.date.timeIntervalSince1970;
                NSDictionary *d = @{
                    @"playing" : @((BOOL)playing), @"title" : text(info, @"Title"), @"artist" : text(info, @"Artist"), @"bundle" : bundle ?: @"",
                    @"length" : @(number(info, @"Duration")), @"at" : @(number(info, @"ElapsedTime")), @"stamp" : @((long long)(stamp * 1000)),
                };
                NSString *same = d.description;
                if (![same isEqual:g_last]) { g_last = same; print_line(d); }
                id art = info[@"kMRMediaRemoteNowPlayingInfoArtworkData"];
                NSData *data = [art isKindOfClass:NSData.class] ? art : NSData.data;
                if (![data isEqual:g_art]) { g_art = data; print_line(@{ @"art" : [data base64EncodedStringWithOptions:0] }); }
            };
            if (!get_client) { finish(@""); return; }
            get_client(q, ^(id client) {
                NSString *parent = client && client_parent ? client_parent(client) : nil;
                finish(parent.length ? parent : client && client_bundle ? client_bundle(client) : @"");
            });
        });
    });
}

/// Changes arrive in bursts; one report follows the last of them.
static void report_soon(void) {
    static unsigned turn;
    unsigned mine = ++turn;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 70 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (mine == turn) report(); });
}

static void obey(NSString *line) {
    if ([line isEqual:@"toggle"]) send_command(COMMAND_TOGGLE, NULL);
    else if ([line isEqual:@"next"]) send_command(COMMAND_NEXT, NULL);
    else if ([line isEqual:@"previous"]) send_command(COMMAND_PREVIOUS, NULL);
    else if ([line hasPrefix:@"seek "] && set_position) set_position([line substringFromIndex:5].doubleValue);
    report_soon();
}

/// Called by perl; both arguments are perl's own and unused.
void now_main(void *perl, void *cv) {
    (void)perl; (void)cv;
    void *mr = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY);
    if (!mr) { fprintf(stderr, "now: MediaRemote did not load\n"); exit(2); }
    RegisterFn reg = (RegisterFn)dlsym(mr, "MRMediaRemoteRegisterForNowPlayingNotifications");
    get_info = (InfoFn)dlsym(mr, "MRMediaRemoteGetNowPlayingInfo");
    get_playing = (PlayingFn)dlsym(mr, "MRMediaRemoteGetNowPlayingApplicationIsPlaying");
    get_client = (ClientFn)dlsym(mr, "MRMediaRemoteGetNowPlayingClient");
    client_bundle = (ClientTextFn)dlsym(mr, "MRNowPlayingClientGetBundleIdentifier");
    client_parent = (ClientTextFn)dlsym(mr, "MRNowPlayingClientGetParentAppBundleIdentifier");
    send_command = (CommandFn)dlsym(mr, "MRMediaRemoteSendCommand");
    set_position = (SeekFn)dlsym(mr, "MRMediaRemoteSetElapsedTime");
    if (!reg || !get_info || !get_playing || !send_command) { fprintf(stderr, "now: MediaRemote has changed\n"); exit(3); }

    reg(dispatch_get_main_queue());
    for (NSString *name in @[ @"InfoDidChange", @"ApplicationIsPlayingDidChange", @"ApplicationDidChange" ])
        [NSNotificationCenter.defaultCenter addObserverForName:[NSString stringWithFormat:@"kMRMediaRemoteNowPlaying%@Notification", name] object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { (void)n; report_soon(); }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        char line[128];
        while (fgets(line, sizeof line, stdin)) {
            NSString *s = [@(line) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
            dispatch_async(dispatch_get_main_queue(), ^{ obey(s); });
        }
        exit(0);
    });
    report();
    CFRunLoopRun();
}
