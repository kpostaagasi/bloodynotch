// Hermes Agent, on this Mac and on the machines Hermes Desktop knows. Its gateway lets every program
// of the same user watch and answer, so nothing is installed in Hermes: `hermes gateway tickets` hands
// out a ticket, and one WebSocket opened with it reaches every chat on that machine. Another machine is
// reached through ssh, with the keys that already work in a terminal. Nothing goes anywhere else.
//
// What a chat looks like in the notch is decided in pulse.blood and talk.blood.

#import "nt.h"
#include <arpa/inet.h>
#include <sys/socket.h>

/// Seconds between two looks at the list of chats while somebody works, and while nobody does.
static const int LOOK_BUSY = 2, LOOK_IDLE = 30, PING_EVERY = 25;
/// Chats that are listened to at the same time, and letters kept of what one of them says.
static const NSUInteger JOINED_MAX = 12, SAID_MAX = 700, TOPIC_MAX = 160;
/// How long a chat is listened to after it has stopped, and how long its last words are kept for
/// somebody who has been away.
static const long long REST_MS = 20 * 60000LL, KEEP_MS = 8 * 3600000LL;
static const NSUInteger CHATS_MAX = 24;
/// A file for another machine travels inside the message.
static const NSUInteger FILE_MAX = 20u << 20;

static long long ms_now(void) { return (long long)(NSDate.date.timeIntervalSince1970 * 1000); }
static NSString *str(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }
static NSDictionary *dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : @{}; }
static NSArray *list(id v) { return [v isKindOfClass:NSArray.class] ? v : @[]; }
static double num(id v) { return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0; }

static NSString *cut(NSString *s, NSUInteger max) {
    if (s.length <= max) return s;
    return [[s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:max].location] stringByAppendingString:@"…"];
}

/// The beginning and the end of `s`: what it is about, and what it wants from you.
static NSString *ends(NSString *s) {
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (s.length <= SAID_MAX) return s;
    NSString *tail = [s substringFromIndex:[s rangeOfComposedCharacterSequenceAtIndex:s.length - SAID_MAX / 3].location];
    return [cut(s, SAID_MAX * 2 / 3) stringByAppendingFormat:@"\n…%@", tail];
}

/// The last part of what is being written.
static NSString *tail(NSString *s) {
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (s.length <= SAID_MAX) return s;
    return [@"…" stringByAppendingString:[s substringFromIndex:[s rangeOfComposedCharacterSequenceAtIndex:s.length - SAID_MAX].location]];
}

/// One conversation that is at work, or was a moment ago.
@interface NTChat : NSObject
@property (nonatomic, copy) NSString *sid, *profile, *title, *source, *tool, *on, *said, *subscription;
@property (nonatomic, assign) long long born, moved;
@property (nonatomic, assign) BOOL working, elsewhere, joined, joining;
@property (nonatomic, assign) double full;                               // percent of its context
@property (nonatomic, strong) NSMutableSet<NSString *> *kids;            // helpers at work
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *asks;      // open questions, oldest first
@property (nonatomic, strong) NSMutableString *flow;                     // the sentence being written
@end
@implementation NTChat
- (instancetype)init {
    if ((self = [super init])) {
        _title = _source = _tool = _on = _said = _subscription = @"";
        _kids = [NSMutableSet set];
        _asks = [NSMutableArray array];
        _flow = [NSMutableString string];
    }
    return self;
}
@end

typedef void (^NTReply)(NSDictionary *result, NSString *error);

/// The connection to the gateway of one machine.
@interface NTLink : NSObject <NSURLSessionWebSocketDelegate>
@property (nonatomic, copy) NSString *name, *label, *program, *state, *why;
@property (nonatomic, copy) NSArray<NSString *> *way;                    // how ssh gets there; empty for this Mac
@property (nonatomic, strong) NSTask *tunnel;
@property (nonatomic, strong) NSPipe *leash;                             // the tunnel ends when this closes
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) NSURLSessionWebSocketTask *socket;
@property (nonatomic, strong) NSMutableDictionary<NSNumber *, NTReply> *calls;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NTChat *> *chats;
@property (nonatomic, copy) NSArray<NSString *> *profiles;
@property (nonatomic, assign) BOOL wanted, opening, plugin, looking;
@property (nonatomic, assign) NSInteger seq;
@property (nonatomic, assign) int tries, rest, since_look, since_ping;
@end

static NSMutableArray<NTLink *> *g_links;
static NSArray<NSString *> *g_far;            // machines to watch besides this Mac
static NSArray<NSString *> *g_allow;          // what Hermes may do with the notch
static NSOperationQueue *g_wire;
static BOOL g_on;

static void tell_links(void) {
    NSMutableArray *all = [NSMutableArray array];
    for (NTLink *l in g_links) [all addObject:@{ @"name" : l.name, @"label" : l.label, @"far" : l.way.count ? @YES : @NO, @"on" : l.wanted ? @YES : @NO, @"state" : l.state, @"why" : l.why ?: @"", @"plugin" : l.plugin ? @YES : @NO }];
    static NSString *last;
    NSString *j = json_text(all);
    if ([j isEqual:last]) return;
    last = j;
    push_event([@"links:" stringByAppendingString:j]);
}

// ---------------------------------------------------------------- getting there

/// The next line `from` has that is a JSON object; greetings of a shell are passed over.
static NSDictionary *next_line(NSFileHandle *from, NSMutableData *rest) {
    for (;;) {
        NSRange end = [rest rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, rest.length)];
        if (end.location != NSNotFound) {
            NSData *line = [rest subdataWithRange:NSMakeRange(0, end.location)];
            [rest replaceBytesInRange:NSMakeRange(0, end.location + 1) withBytes:NULL length:0];
            id o = [NSJSONSerialization JSONObjectWithData:line options:0 error:nil];
            if ([o isKindOfClass:NSDictionary.class]) return o;
            continue;
        }
        NSData *more = from.availableData;
        if (!more.length || rest.length > 1u << 20) return nil;
        [rest appendData:more];
    }
}

static NSArray<NSString *> *ssh_words(NSArray<NSString *> *way, NSArray<NSString *> *options, NSString *command) {
    NSArray *all = @[ @"-T", @"-o", @"BatchMode=yes", @"-o", @"ConnectTimeout=10", @"-o", @"ServerAliveInterval=20", @"-o", @"ServerAliveCountMax=3" ];
    return [[[all arrayByAddingObjectsFromArray:options] arrayByAddingObjectsFromArray:way] arrayByAddingObject:command];
}

/// Asks the gateway there for one ticket that is good for every agent. Blocks for a second or two.
/// Returns "origin" and "ticket", or "why" not.
static NSDictionary *fetch_ticket(NSArray<NSString *> *way, NSString *program) {
    NSTask *task = [[NSTask alloc] init];
    NSString *words = @"gateway tickets --serve --json";
    if (way.count) {
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ssh"];
        // A login without a terminal often has no path to hermes.
        NSString *run = program.length ? [NSString stringWithFormat:@"'%@' %@", program, words] : [NSString stringWithFormat:@"PATH=\"$HOME/.local/bin:$PATH\" hermes %@", words];
        task.arguments = ssh_words(way, @[], run);
    } else {
        task.executableURL = [NSURL fileURLWithPath:program];
        task.arguments = [words componentsSeparatedByString:@" "];
    }
    NSPipe *in = [NSPipe pipe], *out = [NSPipe pipe];
    task.standardInput = in;
    task.standardOutput = out;
    task.standardError = NSFileHandle.fileHandleWithNullDevice;
    fcntl(in.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1);
    if (![task launchAndReturnError:nil]) return @{ @"why" : @"gone" };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ if (task.running) [task terminate]; });
    NSMutableData *rest = [NSMutableData data];
    NSDictionary *hello = next_line(out.fileHandleForReading, rest), *got = nil;
    if ([hello[@"type"] isEqual:@"hello"]) {
        [in.fileHandleForWriting writeData:[@"{\"id\": 1, \"purpose\": \"interactive\"}\n" dataUsingEncoding:NSUTF8StringEncoding] error:nil];
        got = next_line(out.fileHandleForReading, rest);
    }
    [in.fileHandleForWriting closeAndReturnError:nil];
    [task waitUntilExit];
    if (!hello) return @{ @"why" : way.count && task.terminationStatus == 255 ? @"unreachable" : @"old" };
    NSString *ticket = str(got[@"ticket"]), *origin = str(dict(hello[@"endpoint"])[@"api_origin"]);
    // "absent" and "starting" pass; anything else is worth a word.
    if (!ticket.length || ![origin hasPrefix:@"http://127.0.0.1:"]) return @{ @"why" : str(dict(hello[@"error"])[@"code"]).length ? dict(hello[@"error"])[@"code"] : @"refused" };
    return @{ @"origin" : origin, @"ticket" : ticket };
}

/// A port of this Mac nobody uses.
static int free_port(void) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t size = sizeof a;
    int port = fd >= 0 && bind(fd, (struct sockaddr *)&a, sizeof a) == 0 && getsockname(fd, (struct sockaddr *)&a, &size) == 0 ? ntohs(a.sin_port) : 0;
    if (fd >= 0) close(fd);
    return port;
}

static BOOL answers(int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { .sin_len = sizeof a, .sin_family = AF_INET, .sin_port = htons((uint16_t)port), .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    BOOL ok = fd >= 0 && connect(fd, (struct sockaddr *)&a, sizeof a) == 0;
    if (fd >= 0) close(fd);
    return ok;
}

@implementation NTLink

- (instancetype)init {
    if ((self = [super init])) {
        _calls = [NSMutableDictionary dictionary];
        _chats = [NSMutableDictionary dictionary];
        _profiles = @[ @"default" ];
        _way = @[];
        _state = @"off";
        _program = _why = @"";
    }
    return self;
}

- (void)open {
    if (!self.wanted || self.opening || self.socket) return;
    if (!self.way.count && !self.program.length) { self.state = @"absent"; return; }
    self.opening = YES;
    if (![self.state isEqual:@"waiting"]) { self.state = @"connecting"; tell_links(); }
    NSArray *way = self.way;
    NSString *program = self.program;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *t = fetch_ticket(way, program);
        NSString *origin = t[@"origin"];
        NSTask *tunnel = nil;
        NSPipe *leash = nil;
        if (origin && way.count) {
            int port = free_port();
            tunnel = [[NSTask alloc] init];
            leash = [NSPipe pipe];
            tunnel.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ssh"];
            // `cat` waits for its input to end, which happens at the latest when this app does.
            NSString *forward = [NSString stringWithFormat:@"127.0.0.1:%d:%@", port, [origin substringFromIndex:7]];
            tunnel.arguments = ssh_words(way, @[ @"-o", @"ExitOnForwardFailure=yes", @"-L", forward ], @"cat > /dev/null");
            tunnel.standardInput = leash;
            tunnel.standardOutput = tunnel.standardError = NSFileHandle.fileHandleWithNullDevice;
            BOOL up = [tunnel launchAndReturnError:nil];
            for (int i = 0; up && i < 120 && tunnel.running && !answers(port); i++) usleep(100000);
            origin = up && tunnel.running && answers(port) ? [NSString stringWithFormat:@"http://127.0.0.1:%d", port] : nil;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self.opening = NO;
            self.tunnel = tunnel;
            self.leash = leash;
            if (!self.wanted) { [self close]; return; }
            if (origin) [self dial:origin ticket:t[@"ticket"]];
            else [self failed:t[@"why"] ?: @"unreachable"];
        });
    });
}

- (void)dial:(NSString *)origin ticket:(NSString *)ticket {
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    c.timeoutIntervalForRequest = 7 * 86400;
    c.connectionProxyDictionary = @{};
    self.session = [NSURLSession sessionWithConfiguration:c delegate:self delegateQueue:g_wire];
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"ws%@/api/ws", [origin substringFromIndex:4]]];
    self.socket = [self.session webSocketTaskWithURL:url protocols:@[ @"hermes-gateway-v1", [@"hermes-gateway-ticket." stringByAppendingString:ticket] ]];
    self.socket.maximumMessageSize = 64 << 20;
    [self.socket resume];
    [self listen:self.socket];
    NSURLSessionWebSocketTask *mine = self.socket;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (self.socket == mine && ![self.state isEqual:@"ready"]) [self failed:@"refused"]; });
}

- (void)URLSession:(NSURLSession *)session webSocketTask:(NSURLSessionWebSocketTask *)task didOpenWithProtocol:(NSString *)protocol {
    (void)session; (void)protocol;
    dispatch_async(dispatch_get_main_queue(), ^{ if (task == self.socket) [self ready]; });
}

- (void)ready {
    self.state = @"ready";
    self.why = @"";
    self.tries = 0;
    self.since_ping = 0;
    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"0";
    [self call:@"client.capabilities" with:@{ @"client" : @{ @"name" : @"bloodynotch", @"version" : version, @"kind" : @"desktop" } } then:nil];
    [self greet];
    [self call:@"profiles.list" with:@{} then:^(NSDictionary *r, NSString *error) {
        (void)error;
        NSMutableArray *names = [NSMutableArray array];
        for (NSDictionary *p in list(r[@"profiles"])) if (str(dict(p)[@"name"]).length && names.count < 12) [names addObject:p[@"name"]];
        if (names.count) self.profiles = names;
        [self look];
    }];
    tell_links();
}

/// Tells the plugin that a notch is here and what it may be used for. Without the plugin nothing happens.
- (void)greet {
    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"0";
    [self call:@"plugin.bloodynotch.hello" with:@{ @"version" : version, @"allow" : g_allow ?: @[] } then:^(NSDictionary *r, NSString *error) {
        BOOL there = !error && r;
        if (there != self.plugin) { self.plugin = there; tell_links(); }
    }];
}

- (void)drop {
    NSURLSessionWebSocketTask *old = self.socket;
    self.socket = nil;
    [old cancelWithCloseCode:NSURLSessionWebSocketCloseCodeGoingAway reason:nil];
    [self.session invalidateAndCancel];
    self.session = nil;
    [self.leash.fileHandleForWriting closeAndReturnError:nil];
    self.leash = nil;
    if (self.tunnel.running) [self.tunnel terminate];
    self.tunnel = nil;
    self.looking = NO;
    NSArray<NTReply> *open = self.calls.allValues;
    [self.calls removeAllObjects];
    for (NTReply then in open) then(nil, @"The connection to Hermes broke off.");
    for (NTChat *c in self.chats.allValues) { c.joined = c.joining = NO; [c.asks removeAllObjects]; }
}

/// Tries again later: soon at first, once a minute in the end.
- (void)failed:(NSString *)why {
    [self drop];
    static const int RESTS[] = { 2, 5, 15, 30, 60 };
    self.rest = RESTS[MIN(self.tries, 4)];
    self.tries++;
    self.why = why;
    self.state = [@[ @"absent", @"gone" ] containsObject:why] ? @"absent" : @"waiting";
    // What was at work an hour ago says nothing about now.
    if (self.tries > 3) [self.chats removeAllObjects];
    tell_links();
    pulse_soon();
}

- (void)close {
    [self drop];
    [self.chats removeAllObjects];
    self.state = @"off";
    self.why = @"";
    self.tries = self.rest = 0;
    self.plugin = NO;
}

// ---------------------------------------------------------------- the wire

- (void)listen:(NSURLSessionWebSocketTask *)socket {
    [socket receiveMessageWithCompletionHandler:^(NSURLSessionWebSocketMessage *m, NSError *e) {
        if (e || !m) { dispatch_async(dispatch_get_main_queue(), ^{ if (socket == self.socket) [self failed:@"lost"]; }); return; }
        NSData *d = m.type == NSURLSessionWebSocketMessageTypeString ? [m.string dataUsingEncoding:NSUTF8StringEncoding] : m.data;
        NSDictionary *o = d ? dict([NSJSONSerialization JSONObjectWithData:d options:0 error:nil]) : @{};
        dispatch_async(dispatch_get_main_queue(), ^{ if (socket == self.socket) [self hear:o]; });
        [self listen:socket];
    }];
}

- (void)send:(NSDictionary *)message {
    NSURLSessionWebSocketTask *socket = self.socket;
    [socket sendMessage:[[NSURLSessionWebSocketMessage alloc] initWithString:json_text(message)] completionHandler:^(NSError *e) {
        if (e) dispatch_async(dispatch_get_main_queue(), ^{ if (socket == self.socket) [self failed:@"lost"]; });
    }];
}

- (void)call:(NSString *)method with:(NSDictionary *)params then:(NTReply)then {
    if (!self.socket) { if (then) then(nil, @"Hermes is not connected."); return; }
    NSNumber *n = @(++self.seq);
    if (then) self.calls[n] = then;
    [self send:@{ @"jsonrpc" : @"2.0", @"id" : n, @"method" : method, @"params" : params }];
}

- (void)hear:(NSDictionary *)o {
    if (o[@"id"] && !o[@"method"]) {
        NTReply then = [o[@"id"] isKindOfClass:NSNumber.class] ? self.calls[o[@"id"]] : nil;
        if (!then) return;
        [self.calls removeObjectForKey:o[@"id"]];
        NSDictionary *error = [o[@"error"] isKindOfClass:NSDictionary.class] ? o[@"error"] : nil;
        then(error ? nil : dict(o[@"result"]), error ? cut(str(error[@"message"]), 200) : nil);
        return;
    }
    NSDictionary *p = dict(o[@"params"]), *body = dict(p[@"payload"]);
    if (o[@"id"]) {
        // A set of questions goes to everybody who looks at the chat. Everything else that Hermes may
        // want of a window, a password for example, is left to its own.
        NTChat *asker = [o[@"method"] isEqual:@"clarify"] ? self.chats[str(p[@"session_id"])] : nil;
        if (asker) { [self chat:asker opens:o]; pulse_soon(); }
        else [self send:@{ @"jsonrpc" : @"2.0", @"id" : o[@"id"], @"error" : @{ @"code" : @-32601, @"message" : @"not here" } }];
        return;
    }
    NSString *type = str(p[@"type"]);
    if ([type isEqual:@"sessions.changed"]) { self.since_look = MAX(self.since_look, LOOK_IDLE - 1); return; }
    if ([type isEqual:@"plugin.bloodynotch.do"] || [type isEqual:@"plugin.bloodynotch.cancel"]) {
        NSMutableDictionary *m = [body mutableCopy];
        m[@"link"] = self.name;
        if ([type hasSuffix:@"cancel"]) m[@"action"] = @"cancel";
        push_event([@"hermes:" stringByAppendingString:json_text(m)]);
        return;
    }
    NTChat *c = self.chats[str(p[@"session_id"])];
    if (c && [self chat:c hears:type with:body]) pulse_soon();
}

// ---------------------------------------------------------------- chats

- (void)look {
    if (!self.socket || self.looking) return;
    self.looking = YES;
    self.since_look = 0;
    __block NSUInteger left = self.profiles.count;
    for (NSString *profile in self.profiles) [self call:@"session.active_list" with:@{ @"profile" : profile } then:^(NSDictionary *r, NSString *error) {
        if (--left == 0) self.looking = NO;
        if (!error) [self take:list(r[@"sessions"]) of:profile];
    }];
}

- (void)take:(NSArray *)rows of:(NSString *)profile {
    long long now = ms_now();
    NSMutableSet *here = [NSMutableSet set];
    for (id one in rows) {
        NSDictionary *row = dict(one);
        NSString *sid = str(row[@"id"]), *status = str(row[@"status"]);
        BOOL waits = [status isEqual:@"waiting"], works = waits || [status isEqual:@"working"] || [status isEqual:@"starting"];
        NTChat *c = self.chats[sid];
        if (!sid.length || (!c && !works)) continue;
        [here addObject:sid];
        if (!c) {
            c = [[NTChat alloc] init];
            c.sid = sid;
            c.profile = profile;
            c.born = now;
            self.chats[sid] = c;
        }
        if (str(row[@"title"]).length) c.title = cut(row[@"title"], TOPIC_MAX);
        c.source = str(row[@"source"]);
        if (works) c.moved = now;
        // The end is known from the chat itself; the list comes later and only fills gaps.
        if (works && !c.working && !c.joined) c.working = YES;
        if (!works && c.working) { c.working = NO; [c.asks removeAllObjects]; }
        // It waits for something the notch can't give, such as a password.
        c.elsewhere = waits && c.joined && !c.asks.count;
        if (works && !c.joined) [self join:c];
    }
    for (NTChat *c in self.chats.allValues) {
        if (![c.profile isEqual:profile]) continue;
        if (![here containsObject:c.sid]) c.working = NO;
        if (!c.working && now - c.moved > REST_MS) [self leave:c];
        if (!c.working && now - c.moved > ([c.source isEqual:@"cron"] ? REST_MS : KEEP_MS)) [self.chats removeObjectForKey:c.sid];
    }
    while (self.chats.count > CHATS_MAX) {
        NTChat *oldest = nil;
        for (NTChat *c in self.chats.allValues) if (!c.working && (!oldest || c.moved < oldest.moved)) oldest = c;
        if (!oldest) break;
        [self leave:oldest];
        [self.chats removeObjectForKey:oldest.sid];
    }
    pulse_soon();
}

- (void)join:(NTChat *)c {
    NSUInteger n = 0;
    for (NTChat *o in self.chats.allValues) if (o.joined || o.joining) n++;
    if (c.joined || c.joining || n >= JOINED_MAX) return;
    c.joining = YES;
    // Now, not once the reply is here: a question may arrive in between.
    [c.asks removeAllObjects];
    [self call:@"session.resume" with:@{ @"session_id" : c.sid, @"profile" : c.profile, @"omit_messages" : @YES } then:^(NSDictionary *r, NSString *error) {
        c.joining = NO;
        if (error) return;
        c.joined = YES;
        c.subscription = str(r[@"subscription_id"]);
        NSDictionary *info = dict(r[@"info"]);
        if (str(info[@"title"]).length) c.title = cut(info[@"title"], TOPIC_MAX);
        c.full = num(dict(info[@"usage"])[@"context_percent"]);
        for (id p in list(r[@"prompts"])) [self chat:c asks:dict(p)];
        for (id one in list(r[@"open_requests"])) if ([dict(one)[@"method"] isEqual:@"clarify"]) [self chat:c opens:one];
        pulse_soon();
    }];
}

/// Stops listening to a chat.
- (void)leave:(NTChat *)c {
    if (c.joined && c.subscription.length) [self call:@"session.detach" with:@{ @"session_id" : c.sid, @"profile" : c.profile, @"subscription_id" : c.subscription } then:nil];
    c.joined = NO;
}

- (void)chat:(NTChat *)c asks:(NSDictionary *)p {
    NSString *ident = str(p[@"prompt_id"]);
    if (!ident.length) return;
    for (NSDictionary *a in c.asks) if ([a[@"prompt_id"] isEqual:ident]) return;
    [c.asks addObject:p];
    c.moved = ms_now();
}

/// Takes a set of questions apart: each of them is answered by itself.
- (void)chat:(NTChat *)c opens:(NSDictionary *)request {
    NSDictionary *p = dict(request[@"params"]), *given = dict(p[@"answers"]);
    NSString *ident = str(request[@"id"]);
    for (id one in list(p[@"questions"])) {
        NSDictionary *q = dict(one);
        NSString *qid = str(q[@"qid"]);
        if (!qid.length || given[qid]) continue;
        [self chat:c asks:@{ @"kind" : @"clarify", @"prompt_id" : [NSString stringWithFormat:@"%@/%@", ident, qid], @"request" : ident, @"qid" : qid,
                             @"question" : str(q[@"question"]), @"choices" : list(q[@"choices"]), @"multi_select" : q[@"multi_select"] ?: @NO }];
    }
}

/// Forgets the questions for which `key` is `value`.
- (void)chat:(NTChat *)c drops:(NSString *)key of:(NSString *)value {
    [c.asks filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *a, NSDictionary *b) { (void)b; return ![a[key] isEqual:value]; }]];
}

/// Takes in one event of a chat. Returns whether that changes what the notch shows.
- (BOOL)chat:(NTChat *)c hears:(NSString *)type with:(NSDictionary *)p {
    long long now = ms_now();
    if ([type isEqual:@"message.delta"]) {
        c.moved = now;
        // Nothing instead of text marks the end of a paragraph.
        if (!str(p[@"text"]).length) { [c.flow setString:@""]; return NO; }
        [c.flow appendString:p[@"text"]];
        if (c.flow.length > 4 * SAID_MAX) [c.flow deleteCharactersInRange:NSMakeRange(0, c.flow.length - 2 * SAID_MAX)];
        c.said = tail(c.flow);
        c.tool = c.on = @"";
        return YES;
    }
    if ([type isEqual:@"tool.start"]) {
        c.moved = now;
        c.working = YES;
        c.tool = str(p[@"name"]);
        c.on = cut(str(p[@"context"]), TOPIC_MAX);
        return YES;
    }
    if ([type isEqual:@"reasoning.delta"] || [type isEqual:@"thinking.delta"]) {
        c.moved = now;
        if ([c.tool isEqual:@"thinking"]) return NO;
        c.tool = @"thinking";
        c.on = @"";
        return YES;
    }
    if ([type isEqual:@"message.start"]) {
        c.moved = now;
        c.working = YES;
        c.tool = c.on = c.said = @"";
        [c.flow setString:@""];
        return YES;
    }
    if ([type isEqual:@"message.interim"]) { if (str(p[@"text"]).length) c.said = ends(p[@"text"]); return YES; }
    if ([type isEqual:@"message.complete"]) {
        c.moved = now;
        c.working = NO;
        c.tool = c.on = @"";
        [c.kids removeAllObjects];
        [c.asks removeAllObjects];
        if (str(p[@"text"]).length) c.said = ends(p[@"text"]);
        else if (str(p[@"error"]).length) c.said = ends(p[@"error"]);
        double full = num(dict(p[@"usage"])[@"context_percent"]);
        if (full > 0) c.full = full;
        return YES;
    }
    if ([type isEqual:@"clarify.request"] || [type isEqual:@"approval.request"]) { [self chat:c asks:p]; return YES; }
    if ([type isEqual:@"clarify.settled"] || [type isEqual:@"approval.settled"]) { [self chat:c drops:@"prompt_id" of:str(p[@"prompt_id"])]; return YES; }
    if ([type isEqual:@"request.cancel"]) { [self chat:c drops:@"request" of:str(p[@"id"])]; return YES; }
    if ([type isEqual:@"approval.cancelled"]) { [c.asks removeAllObjects]; return YES; }
    if ([type isEqual:@"subagent.start"]) { [c.kids addObject:str(p[@"subagent_id"])]; c.moved = now; return YES; }
    if ([type isEqual:@"subagent.complete"]) { [c.kids removeObject:str(p[@"subagent_id"])]; c.moved = now; return YES; }
    if ([type isEqual:@"session.title"]) { if (str(p[@"title"]).length) c.title = cut(p[@"title"], TOPIC_MAX); return YES; }
    if ([type isEqual:@"session.usage"]) {
        double full = num(dict(p[@"usage"])[@"context_percent"]);
        if (full <= 0 || full == c.full) return NO;
        c.full = full;
        return YES;
    }
    // The gateway let go of the chat or lost its place in it: join again.
    if ([type isEqual:@"session.replay_gap"] || [type isEqual:@"session.reclaimed"]) { c.joined = NO; self.since_look = LOOK_IDLE; return NO; }
    if ([type hasPrefix:@"subagent."] || [type hasPrefix:@"tool."]) c.moved = now;
    return NO;
}

/// Once a second.
- (void)tick {
    if (!self.wanted) return;
    if (!self.socket) {
        if (!self.opening && --self.rest <= 0) [self open];
        return;
    }
    if (![self.state isEqual:@"ready"]) return;
    BOOL busy = NO;
    for (NTChat *c in self.chats.allValues) if (c.working) busy = YES;
    if (++self.since_look >= (busy ? LOOK_BUSY : LOOK_IDLE)) [self look];
    if (++self.since_ping < PING_EVERY) return;
    self.since_ping = 0;
    NSURLSessionWebSocketTask *socket = self.socket;
    __block BOOL back = NO;
    [socket sendPingWithPongReceiveHandler:^(NSError *e) { dispatch_async(dispatch_get_main_queue(), ^{ back = !e; }); }];
    // A Mac that slept keeps a connection that leads nowhere.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (!back && socket == self.socket) [self failed:@"lost"]; });
    if (self.plugin) [self greet];
}
@end

// ---------------------------------------------------------------- what the notch gets to see

static NSString *const DESKTOP = @"com.nousresearch.hermes-bundled";

static NSString *hermes_app(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ path = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:DESKTOP].path ?: @""; });
    return path;
}

/// The words people read on the buttons of a permission, and what Hermes calls them.
static NSArray<NSString *> *labels(NSDictionary *ask) {
    NSDictionary *said = @{ @"once" : @"Allow once", @"session" : @"In this chat", @"always" : @"Always", @"deny" : @"Deny" };
    NSMutableArray *out = [NSMutableArray array];
    BOOL approval = [ask[@"kind"] isEqual:@"approval"];
    for (NSString *c in list(ask[@"choices"])) if (str(c).length) [out addObject:cut(approval ? said[c] ?: c : c, 120)];
    return out;
}

static NSDictionary *question(NTChat *c) {
    NSDictionary *a = c.asks.firstObject;
    if (!a) return c.elsewhere ? @{ @"id" : @"elsewhere", @"kind" : @"elsewhere", @"text" : @"", @"more" : @"", @"choices" : @[], @"until" : @0, @"many" : @NO, @"left" : @0 } : nil;
    BOOL approval = [a[@"kind"] isEqual:@"approval"];
    // A list of jobs has to be gone through one by one, which takes more room than there is here.
    BOOL here = !list(a[@"jobs"]).count;
    return @{ @"id" : a[@"prompt_id"], @"kind" : !here ? @"elsewhere" : approval ? @"approval" : @"clarify", @"text" : cut(str(approval ? a[@"description"] : a[@"question"]), 600),
              @"more" : approval ? cut(str(a[@"command"]), 900) : @"", @"choices" : here ? labels(a) : @[], @"until" : @((long long)(num(a[@"deadline_at"]) * 1000)),
              @"many" : [a[@"multi_select"] isEqual:@YES] ? @YES : @NO, @"left" : @(c.asks.count) };
}

NSArray<NSDictionary *> *hermes_lives(void) {
    NSMutableArray *all = [NSMutableArray array];
    // Whoever has Hermes in front sees for himself what its chats are doing.
    pid_t app = [NSRunningApplication runningApplicationsWithBundleIdentifier:DESKTOP].firstObject.processIdentifier;
    for (NTLink *l in g_links) {
        NSArray<NTChat *> *chats = [l.chats.allValues sortedArrayUsingComparator:^NSComparisonResult(NTChat *a, NTChat *b) { return a.born < b.born ? NSOrderedAscending : a.born > b.born ? NSOrderedDescending : [a.sid compare:b.sid]; }];
        for (NTChat *c in chats) {
            NSDictionary *ask = question(c);
            NSMutableDictionary *v = [@{ @"id" : [NSString stringWithFormat:@"hm:%@/%@", l.name, c.sid], @"name" : @"hermes", @"title" : c.title, @"path" : hermes_app(), @"pid" : @(app),
                                         @"machine" : l.way.count ? l.label : @"", @"wrote" : @(c.moved), @"read" : @0, @"born" : @(c.born), @"says" : c.working || ask ? @"working" : @"still",
                                         @"here" : @YES, @"tool" : c.tool, @"on" : c.on, @"said" : c.said, @"full" : @(c.full), @"kids" : @(c.kids.count), @"quiet" : [c.source isEqual:@"cron"] ? @YES : @NO } mutableCopy];
            if (ask) v[@"ask"] = ask;
            [all addObject:v];
        }
    }
    return all;
}

BOOL hermes_linked(void) {
    for (NTLink *l in g_links) if ([l.state isEqual:@"ready"]) return YES;
    return NO;
}

// ---------------------------------------------------------------- what the notch asks for

static NTLink *link_named(NSString *name) {
    for (NTLink *l in g_links) if ([l.name isEqual:name]) return l;
    return nil;
}

/// The link and the chat behind "hm:oracle/local-…".
static NTLink *link_of(NSString *ident, NSString **sid) {
    if (![ident hasPrefix:@"hm:"]) return nil;
    NSRange slash = [ident rangeOfString:@"/"];
    if (slash.location == NSNotFound) return nil;
    *sid = [ident substringFromIndex:slash.location + 1];
    return link_named([ident substringWithRange:NSMakeRange(3, slash.location - 3)]);
}

static void unsent(NSString *why) { push_event([@"unsent:" stringByAppendingString:why ?: @"Hermes did not take it."]); }

/// Passes on the answer to the question "ask": the choice "pick", several "picks", or "text".
static void answer(NTLink *l, NTChat *c, NSDictionary *m) {
    NSDictionary *a = nil;
    for (NSDictionary *one in c.asks) if ([one[@"prompt_id"] isEqual:m[@"ask"]]) a = one;
    if (!a) return;
    BOOL approval = [a[@"kind"] isEqual:@"approval"];
    NSArray *choices = list(a[@"choices"]);
    NSMutableArray *picked = [NSMutableArray array];
    for (id n in list(m[@"picks"])) if ([n isKindOfClass:NSNumber.class] && [n unsignedIntegerValue] < choices.count) [picked addObject:choices[[n unsignedIntegerValue]]];
    // Several answers travel as a list, a single one as it is.
    NSString *said = str(m[@"text"]).length ? m[@"text"] : !picked.count ? @"" : [a[@"multi_select"] isEqual:@YES] ? json_text(picked) : str(picked[0]);
    if (!said.length || (approval && ![choices containsObject:said])) return;
    NTReply then = ^(NSDictionary *r, NSString *error) {
        (void)r;
        if (!error) return;  // the next question comes by itself
        unsent(error);
        c.joined = NO;       // the chat knows best what is still open
        [l join:c];
    };
    [c.asks removeObject:a];
    pulse_soon();
    if (a[@"request"]) { [l call:@"clarify.lock" with:@{ @"request_id" : a[@"request"], @"question_id" : a[@"qid"], @"answer" : said } then:then]; return; }
    [l call:approval ? @"approval.respond" : @"clarify.respond" with:@{ @"session_id" : c.sid, @"profile" : c.profile, @"execution_generation" : a[@"execution_generation"] ?: @0,
                                                                        @"prompt_id" : a[@"prompt_id"], approval ? @"choice" : @"answer" : said } then:then];
}

static void submit(NTLink *l, NSString *sid, NSString *profile, NSDictionary *m) {
    NSString *refs = [list(m[@"refs"]) componentsJoinedByString:@"\n"], *text = str(m[@"text"]), *ident = [NSString stringWithFormat:@"hm:%@/%@", l.name, sid];
    if (refs.length) text = [NSString stringWithFormat:@"%@\n\n%@", refs, text];
    NSMutableDictionary *p = [@{ @"session_id" : sid, @"profile" : profile, @"submission_id" : NSUUID.UUID.UUIDString, @"text" : text, @"surface" : @"desktop" } mutableCopy];
    if (list(m[@"pictures"]).count) p[@"attachments"] = m[@"pictures"];
    [l call:@"prompt.submit" with:p then:^(NSDictionary *r, NSString *error) {
        (void)r;
        if (error) { unsent(error); return; }
        push_event([@"sent:" stringByAppendingString:json_text(@{ @"id" : ident, @"wid" : m[@"wid"] ?: @0 })]);
        l.since_look = LOOK_IDLE;
    }];
}

/// Hands over the files one after the other, then the words.
static void attach(NTLink *l, NSString *sid, NSString *profile, NSMutableArray<NSDictionary *> *files, NSDictionary *m) {
    NSDictionary *f = files.firstObject;
    if (!f) { submit(l, sid, profile, m); return; }
    [files removeObjectAtIndex:0];
    NTReply then = ^(NSDictionary *r, NSString *error) {
        if (error) { unsent([NSString stringWithFormat:@"Hermes did not take %@.", f[@"name"]]); return; }
        // Both only lie ready now: a picture has to be listed with the message, a file named in it.
        NSMutableDictionary *with = [m mutableCopy];
        if (f[@"picture"]) with[@"pictures"] = [list(m[@"pictures"]) arrayByAddingObject:@{ @"path" : str(r[@"path"]), @"mime" : str(r[@"mime"]).length ? r[@"mime"] : @"image/jpeg" }];
        else if (str(r[@"ref_text"]).length) with[@"refs"] = [list(m[@"refs"]) arrayByAddingObject:r[@"ref_text"]];
        attach(l, sid, profile, files, with);
    };
    NSMutableDictionary *p = [@{ @"session_id" : sid, @"profile" : profile } mutableCopy];
    if (f[@"picture"]) {
        p[@"content_base64"] = [f[@"picture"] base64EncodedStringWithOptions:0];
        p[@"filename"] = f[@"name"];
        [l call:@"image.attach_bytes" with:p then:then];
        return;
    }
    p[@"name"] = f[@"name"];
    if (!l.way.count) { p[@"path"] = f[@"path"]; [l call:@"file.attach" with:p then:then]; return; }
    NSString *path = f[@"path"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSNumber *size = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil][NSFileSize];
        NSData *d = size && size.unsignedLongLongValue <= FILE_MAX ? [NSData dataWithContentsOfFile:path] : nil;
        NSString *body = d ? [@"data:application/octet-stream;base64," stringByAppendingString:[d base64EncodedStringWithOptions:0]] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!body) { unsent([NSString stringWithFormat:@"%@ is a folder or larger than 20 MB.", f[@"name"]]); return; }
            p[@"data_url"] = body;
            [l call:@"file.attach" with:p then:then];
        });
    });
}

/// Writes to a chat, or begins a new one when there is none.
static void write_to(NTLink *l, NSString *sid, NSDictionary *m) {
    if (![l.state isEqual:@"ready"]) { unsent(@"Hermes is not connected."); return; }
    NSMutableArray *files = [NSMutableArray array];
    for (NSString *path in list(m[@"files"])) if (str(path).length) [files addObject:@{ @"path" : path, @"name" : path.lastPathComponent }];
    NSData *shot = [m[@"wid"] unsignedIntValue] ? window_picture([m[@"wid"] unsignedIntValue]) : nil;
    if (shot) [files addObject:@{ @"picture" : shot, @"name" : @"window.jpg" }];
    NTChat *c = sid.length ? l.chats[sid] : nil;
    if (sid.length) {
        NSString *profile = c.profile ?: @"default";
        if (!c.joined && !m[@"again"]) {
            // Hermes takes words only from somebody who is in the chat, and nobody is after it was started again.
            [l call:@"session.resume" with:@{ @"session_id" : sid, @"profile" : profile, @"omit_messages" : @YES } then:^(NSDictionary *r, NSString *error) {
                if (error) { unsent(error); return; }
                c.joined = YES;
                c.subscription = str(r[@"subscription_id"]);
                for (id p in list(r[@"prompts"])) [l chat:c asks:dict(p)];
                NSMutableDictionary *once = [m mutableCopy];
                once[@"again"] = @YES;
                write_to(l, sid, once);
            }];
            return;
        }
        if (!c.working || files.count) { attach(l, sid, profile, files, m); return; }
        // In the middle of its work it hears you after the next step.
        [l call:@"session.steer" with:@{ @"session_id" : sid, @"profile" : profile, @"text" : str(m[@"text"]) } then:^(NSDictionary *r, NSString *error) {
            (void)r;
            if (error) submit(l, sid, profile, m);
            else push_event([@"sent:" stringByAppendingString:json_text(@{ @"id" : [NSString stringWithFormat:@"hm:%@/%@", l.name, sid], @"wid" : @0 })]);
        }];
        return;
    }
    NSString *version = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"0";
    NSDictionary *p = @{ @"request_id" : NSUUID.UUID.UUIDString, @"source" : @"gui", @"profile" : @"default", @"client" : @{ @"name" : @"bloodynotch", @"version" : version, @"kind" : @"desktop" } };
    [l call:@"session.create" with:p then:^(NSDictionary *r, NSString *error) {
        NSString *made = str(r[@"session_id"]);
        if (error || !made.length) { unsent(error); return; }
        attach(l, made, @"default", files, m);
    }];
}

/// The last lines of a chat, oldest first.
static void read_chat(NTLink *l, NSString *sid, NSString *ident) {
    [l call:@"session.transcript" with:@{ @"session_id" : sid, @"profile" : l.chats[sid].profile ?: @"default", @"order" : @"latest", @"limit" : @12 } then:^(NSDictionary *r, NSString *error) {
        if (error) return;
        NSMutableArray *lines = [NSMutableArray array];
        for (id one in list(r[@"rows"])) {
            NSDictionary *row = dict(one);
            NSString *who = str(row[@"role"]), *text = [str(row[@"text"]) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            if ([row[@"row_kind"] isEqual:@"message"] && text.length && ([who isEqual:@"user"] || [who isEqual:@"assistant"])) [lines addObject:@{ @"mine" : @([who isEqual:@"user"]), @"text" : cut(text, 6000) }];
        }
        push_event([@"lines:" stringByAppendingString:json_text(@{ @"id" : ident, @"lines" : lines })]);
    }];
}

void hermes_do(NSDictionary *m) {
    NSString *what = str(m[@"act"]), *ident = str(m[@"to"]), *sid = @"";
    if ([what isEqual:@"done"]) {
        [link_named(str(m[@"link"])) call:@"plugin.bloodynotch.done" with:@{ @"call" : str(m[@"call"]), @"ok" : m[@"ok"] ?: @NO, @"result" : m[@"result"] ?: @"" } then:nil];
        return;
    }
    NTLink *l = ident.length ? link_of(ident, &sid) : link_named(str(m[@"link"]));
    if (!l) return;
    NTChat *c = l.chats[sid];
    if ([what isEqual:@"answer"] && c) answer(l, c, m);
    else if ([what isEqual:@"write"]) write_to(l, sid, m);
    else if ([what isEqual:@"read"]) read_chat(l, sid, ident);
    else if ([what isEqual:@"stop"] && c) [l call:@"session.interrupt" with:@{ @"session_id" : sid, @"profile" : c.profile } then:nil];
    else if ([what isEqual:@"open"]) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[@"hermes://open/" stringByAppendingString:sid]]];
}

// ---------------------------------------------------------------- which machines

/// Where `hermes` is on this Mac, empty when it is not.
static NSString *own_hermes(void) {
    for (NSString *p in @[ @"~/.local/bin/hermes", @"/opt/homebrew/bin/hermes", @"/usr/local/bin/hermes" ])
        if ([NSFileManager.defaultManager isExecutableFileAtPath:p.stringByExpandingTildeInPath]) return p.stringByExpandingTildeInPath;
    return @"";
}

static BOOL plain(NSString *s, NSString *pattern) { return s.length && [s rangeOfString:pattern options:NSRegularExpressionSearch].location != NSNotFound; }

/// How ssh gets to the machine of `c`, nil when the entry holds anything that is not a plain name.
static NSArray<NSString *> *way_to(NSDictionary *c) {
    NSString *host = str(c[@"host"]), *user = str(c[@"user"]), *key = str(c[@"keyPath"]);
    if (!plain(host, @"^[A-Za-z0-9][A-Za-z0-9._:-]*$") || (user.length && !plain(user, @"^[A-Za-z0-9_][A-Za-z0-9._-]*$"))) return nil;
    NSMutableArray *way = [NSMutableArray array];
    if (num(c[@"port"]) > 0) [way addObjectsFromArray:@[ @"-p", [NSString stringWithFormat:@"%d", (int)num(c[@"port"])] ]];
    if (key.length) [way addObjectsFromArray:@[ @"-i", key.stringByExpandingTildeInPath ]];
    [way addObjectsFromArray:@[ @"--", user.length ? [NSString stringWithFormat:@"%@@%@", user, host] : host ]];
    return way;
}

/// This Mac, and every machine Hermes Desktop reaches over ssh.
static void find_links(void) {
    NSMutableArray<NTLink *> *all = [NSMutableArray array];
    NTLink *(^kept)(NSString *) = ^(NSString *name) {
        NTLink *l = link_named(name) ?: [[NTLink alloc] init];
        l.name = name;
        [all addObject:l];
        return l;
    };
    NTLink *own = kept(@"mac");
    own.label = @"This Mac";
    own.program = own_hermes();
    NSData *d = [NSData dataWithContentsOfFile:@"~/.hermes/gateway-connections.json".stringByExpandingTildeInPath];
    NSDictionary *known = d ? dict([NSJSONSerialization JSONObjectWithData:d options:0 error:nil]) : @{};
    for (id one in list(known[@"connections"])) {
        NSDictionary *c = dict(one);
        NSString *name = str(c[@"id"]), *program = str(c[@"remoteHermesPath"]);
        NSArray *way = [c[@"kind"] isEqual:@"ssh"] ? way_to(c) : nil;
        if (!way || !plain(name, @"^[A-Za-z0-9._-]+$") || [name isEqual:@"mac"] || (program.length && !plain(program, @"^[A-Za-z0-9._/~+-]+$"))) continue;
        NTLink *l = kept(name);
        l.label = str(c[@"label"]).length ? cut(c[@"label"], 24) : str(c[@"host"]);
        l.way = way;
        l.program = program;
    }
    for (NTLink *l in g_links) if (![all containsObject:l]) { l.wanted = NO; [l close]; }
    g_links = all;
}

static void keep_links(void) {
    for (NTLink *l in g_links) {
        BOOL want = g_on && (l.way.count ? [g_far containsObject:l.name] : l.program.length > 0);
        if (want == l.wanted) continue;
        l.wanted = want;
        if (want) [l open]; else [l close];
    }
    tell_links();
    pulse_soon();
}

void hermes_run(BOOL on, NSArray<NSString *> *far, NSArray<NSString *> *allow) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        g_wire = [[NSOperationQueue alloc] init];
        g_wire.maxConcurrentOperationCount = 1;
        g_links = [NSMutableArray array];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:NSWorkspaceDidWakeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
            (void)n;
            for (NTLink *l in g_links) { l.tries = 0; l.rest = 3; l.since_ping = PING_EVERY; }
        }];
    });
    g_on = on;
    g_far = far ?: @[];
    BOOL news = ![g_allow isEqual:allow ?: @[]];
    g_allow = allow ?: @[];
    find_links();
    keep_links();
    if (news) for (NTLink *l in g_links) if (l.socket && [l.state isEqual:@"ready"]) [l greet];
}

void hermes_tick(void) {
    static int seconds;
    // A machine may have been added in Hermes Desktop, or Hermes itself may be new here.
    if (g_on && ++seconds % 60 == 0) { find_links(); keep_links(); }
    for (NTLink *l in g_links.copy) [l tick];
}

void hermes_quit(void) { for (NTLink *l in g_links) { l.wanted = NO; [l close]; } }
