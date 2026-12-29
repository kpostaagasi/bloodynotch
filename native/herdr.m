// Herdr Core keeps agents running on this and on other machines and knows what each of them is doing.
// One that is blocked has a question on its screen. The notch reads it there and answers with a key,
// so nothing has to be set up in the agent.

#import "nt.h"

/// Seconds between two lists, with and without anybody on them, and between two looks at a blocked screen.
static const unsigned LIST_EVERY = 3, LIST_IDLE_EVERY = 15, READ_EVERY = 4;
/// Letters and lines kept from the end of a screen.
static const NSUInteger SCREEN_MAX = 2400, LINES_MAX = 40;

static NSArray<NSDictionary *> *g_sessions;
static NSMutableDictionary<NSString *, NSString *> *g_asking;      // address -> its screen
static NSMutableDictionary<NSString *, NSNumber *> *g_read_at;
static unsigned g_seconds, g_next;
static BOOL g_listing;

static NSString *hc_path(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSString *p in @[ @"~/.local/bin/herdr-core", @"/opt/homebrew/bin/herdr-core", @"/usr/local/bin/herdr-core", @"/opt/homebrew/bin/hc" ])
            if (!path && [NSFileManager.defaultManager isExecutableFileAtPath:p.stringByExpandingTildeInPath]) path = p.stringByExpandingTildeInPath;
    });
    return path;
}

BOOL herdr_here(void) { return hc_path() != nil; }

/// Runs hc with these words. `then` gets what it printed on the main thread, nothing when it failed.
static void hc(NSArray<NSString *> *words, void (^then)(id answer)) {
    if (!hc_path()) return;
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:hc_path()];
    task.arguments = words;
    NSPipe *out = [NSPipe pipe];
    task.standardOutput = out;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil]) { if (then) then(nil); return; }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSData *data = [out.fileHandleForReading readDataToEndOfFile];
        [task waitUntilExit];
        id answer = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ if (then) then(answer); });
    });
}

static BOOL is_address(NSString *a) { return a.length && [a rangeOfString:@"^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)?$" options:NSRegularExpressionSearch].location != NSNotFound; }

/// The words on a screen without its frames, its empty lines and the room between columns.
static NSString *words_on(NSString *screen) {
    static NSRegularExpression *frames, *gaps;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        frames = [NSRegularExpression regularExpressionWithPattern:@"[\\u2500-\\u259F\\u2800-\\u28FF]" options:0 error:nil];
        gaps = [NSRegularExpression regularExpressionWithPattern:@"[ \\t]{3,}" options:0 error:nil];
    });
    NSMutableArray *kept = [NSMutableArray array];
    for (NSString *raw in [screen componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *line = [frames stringByReplacingMatchesInString:raw options:0 range:NSMakeRange(0, raw.length) withTemplate:@" "];
        line = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        line = [gaps stringByReplacingMatchesInString:line options:0 range:NSMakeRange(0, line.length) withTemplate:@"  "];
        if (line.length) [kept addObject:line];
    }
    if (kept.count > LINES_MAX) [kept removeObjectsInRange:NSMakeRange(0, kept.count - LINES_MAX)];
    NSString *text = [kept componentsJoinedByString:@"\n"];
    return text.length > SCREEN_MAX ? [text substringFromIndex:[text rangeOfComposedCharacterSequenceAtIndex:text.length - SCREEN_MAX].location] : text;
}

/// The last part of the screen of `address`, or nothing.
static void read_screen(NSString *address, void (^then)(NSString *text)) {
    hc(@[ @"read", address, @"--json" ], ^(id answer) {
        NSString *text = [answer isKindOfClass:NSDictionary.class] && [answer[@"text"] isKindOfClass:NSString.class] ? answer[@"text"] : nil;
        then(text ? words_on(text) : nil);
    });
}

static void look_at_question(NSString *address) {
    NSNumber *before = g_read_at[address];
    if (before && g_seconds - before.unsignedIntValue < READ_EVERY) return;
    g_read_at[address] = @(g_seconds);
    read_screen(address, ^(NSString *text) {
        // It may have moved on in the meantime. A screen nobody can read still has a question on it.
        if (!text.length) text = g_asking[address] ?: @"?";
        if (!g_read_at[address] || [g_asking[address] isEqual:text]) return;
        g_asking[address] = text;
        pulse_soon();
    });
}

static void take(id answer, NSSet<NSString *> *agents) {
    NSArray *list = [answer isKindOfClass:NSDictionary.class] && [answer[@"terminals"] isKindOfClass:NSArray.class] ? answer[@"terminals"] : @[];
    NSMutableArray *found = [NSMutableArray array];
    NSMutableSet *blocked = [NSMutableSet set];
    long long ms = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    for (NSDictionary *t in list) {
        if (![t isKindOfClass:NSDictionary.class] || ![t[@"state"] isEqual:@"live"] || ![t[@"status"] isKindOfClass:NSString.class]) continue;
        NSString *address = [t[@"address"] description] ?: @"", *agent = [t[@"agent"] description].lowercaseString ?: @"";
        if (![agents containsObject:agent] || !is_address(address)) continue;
        if ([t[@"status"] isEqual:@"blocked"]) [blocked addObject:address];
        NSRange slash = [address rangeOfString:@"/"];
        [found addObject:@{ @"id" : [@"hc:" stringByAppendingString:address], @"name" : agent, @"cwd" : [t[@"cwd"] description] ?: @"",
                            @"machine" : slash.location == NSNotFound ? @"" : [address substringToIndex:slash.location],
                            @"says" : [@[ @"working", @"blocked" ] containsObject:t[@"status"]] ? @"working" : @"still", @"blocked" : [t[@"status"] isEqual:@"blocked"] ? @YES : @NO, @"wrote" : @(ms) }];
    }
    for (NSString *a in g_read_at.allKeys) if (![blocked containsObject:a]) { [g_read_at removeObjectForKey:a]; [g_asking removeObjectForKey:a]; }
    for (NSString *a in blocked) look_at_question(a);
    g_sessions = found;
}

/// Once a second while the agents are watched.
void herdr_tick(NSSet<NSString *> *agents) {
    if (!g_asking) { g_asking = [NSMutableDictionary dictionary]; g_read_at = [NSMutableDictionary dictionary]; }
    if (++g_seconds < g_next || g_listing || !hc_path()) return;
    g_listing = YES;
    hc(@[ @"ls", @"--json" ], ^(id answer) {
        g_listing = NO;
        take(answer, agents);
        g_next = g_seconds + (answer ? (g_sessions.count ? LIST_EVERY : LIST_IDLE_EVERY) : 300);
        pulse_soon();
    });
}

void herdr_stop(void) { g_sessions = nil; g_next = 0; [g_asking removeAllObjects]; [g_read_at removeAllObjects]; }

NSArray<NSDictionary *> *herdr_lives(void) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSDictionary *s in g_sessions) {
        NSMutableDictionary *v = [s mutableCopy];
        NSString *screen = g_asking[[s[@"id"] substringFromIndex:3]];
        if (screen) v[@"screen"] = screen;
        // The journals of agents on this Mac can be read as well.
        if (![s[@"machine"] length]) steps_fill(v, 0, 0);
        [all addObject:v];
    }
    return all;
}

/// Whether answer number `n` is still on the screen in these words.
static BOOL still_asks(NSString *screen, NSString *key, NSString *label) {
    for (NSString *line in [screen componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSRange at = [line rangeOfString:[key stringByAppendingString:@". "]];
        if (at.location != NSNotFound && at.location < 12 && [line rangeOfString:[label substringToIndex:MIN(label.length, 18u)]].location != NSNotFound) return YES;
    }
    return NO;
}

/// Puts the files beside the terminal, on its own machine, and adds to `text` where they are.
static void put_files(NSString *address, NSMutableArray *files, NSString *text, void (^then)(NSString *text)) {
    NSString *path = [files.firstObject description];
    if (!path.length) { then(text); return; }
    [files removeObjectAtIndex:0];
    hc(@[ @"put", address, path, @"--json" ], ^(id answer) {
        NSString *there = [answer isKindOfClass:NSDictionary.class] && [answer[@"path"] isKindOfClass:NSString.class] ? answer[@"path"] : nil;
        if (there) put_files(address, files, [text stringByAppendingFormat:@"\n%@", there], then); else then(nil);
    });
}

/// "answer" with "key" and "label", "write" with "text" and "files", "read", "stop" and "open".
void herdr_do(NSDictionary *m) {
    NSString *what = m[@"act"], *address = [[m[@"to"] description] substringFromIndex:3];
    if (!is_address(address)) return;
    void (^soon)(id) = ^(id answer) { (void)answer; g_next = 0; };
    if ([what isEqual:@"answer"]) {
        NSString *key = [m[@"key"] description] ?: @"", *label = [m[@"label"] description] ?: @"";
        if ([key rangeOfString:@"^([0-9]|enter|esc)$" options:NSRegularExpressionSearch].location == NSNotFound) return;
        // The agent may have asked something else since. Nobody answers a question they haven't read.
        read_screen(address, ^(NSString *text) {
            if (!text || (label.length && !still_asks(text, key, label))) { push_event(@"unsent:The question has changed."); [g_read_at removeObjectForKey:address]; g_next = 0; return; }
            hc(@[ @"keys", address, key ], soon);
        });
    }
    else if ([what isEqual:@"write"] && [m[@"text"] length]) {
        NSArray *files = [m[@"files"] isKindOfClass:NSArray.class] ? m[@"files"] : @[];
        put_files(address, [files mutableCopy], m[@"text"], ^(NSString *text) {
            if (!text) { push_event(@"unsent:Herdr Core did not take the file."); return; }
            hc(@[ @"send", address, @"--", text ], ^(id answer) {
                soon(nil);
                push_event(answer ? [@"sent:" stringByAppendingString:json_text(@{ @"id" : m[@"to"], @"wid" : @0 })] : @"unsent:Herdr Core did not take it.");
            });
        });
    }
    else if ([what isEqual:@"read"]) read_screen(address, ^(NSString *text) { if (text) push_event([@"lines:" stringByAppendingString:json_text(@{ @"id" : m[@"to"], @"screen" : text })]); });
    else if ([what isEqual:@"stop"]) hc(@[ @"interrupt", address ], soon);
    else if ([what isEqual:@"open"]) herdr_attach(address);
}

void herdr_attach(NSString *address) {
    // The address ends up in a script, so it may hold nothing but a name.
    if (!hc_path() || !is_address(address)) return;
    NSURL *ghostty = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.mitchellh.ghostty"];
    if (ghostty) {
        NSTask *open = [[NSTask alloc] init];
        open.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
        open.arguments = @[ @"-na", ghostty.path, @"--args", @"-e", hc_path(), @"attach", address ];
        [open launchAndReturnError:nil];
        return;
    }
    // Every other terminal opens a script that attaches and deletes itself.
    NSString *script = [NSTemporaryDirectory() stringByAppendingPathComponent:@"bloodynotch-attach.command"];
    NSString *text = [NSString stringWithFormat:@"#!/bin/sh\nrm -f \"$0\"\nexec '%@' attach '%@'\n", hc_path(), address];
    if (![text writeToFile:script atomically:YES encoding:NSUTF8StringEncoding error:nil]) return;
    [NSFileManager.defaultManager setAttributes:@{ NSFilePosixPermissions : @0700 } ofItemAtPath:script error:nil];
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:script]];
}
