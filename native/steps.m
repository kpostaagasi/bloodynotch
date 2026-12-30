// What the agents in the terminals are doing, from the journals they keep for themselves. The journals
// are only read, only their last part, and only after the terminal has moved. What a step is called in
// the notch is decided in pulse.blood.

#import "nt.h"
#include <dlfcn.h>
#include <libproc.h>
#include <sqlite3.h>
#include <sys/stat.h>

/// How much of a journal is read when it is met for the first time.
static const off_t TAIL = 256 << 10;
static const NSUInteger SAID_MAX = 700, ON_MAX = 160;

/// Where we are in the journal of one agent, and what it said last. Changed on the main thread only.
@interface NTDiary : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, assign) off_t at;
@property (nonatomic, assign) long long wrote, sought;
@property (nonatomic, assign) BOOL busy;
@property (nonatomic, copy) NSDictionary *now;      // title, tool, on, said, full, ask
@end
@implementation NTDiary
@end

static NSMutableDictionary<NSString *, NTDiary *> *g_diaries;
static dispatch_queue_t g_reader;

static NSString *str(id v) { return [v isKindOfClass:NSString.class] ? v : @""; }
static NSDictionary *dict(id v) { return [v isKindOfClass:NSDictionary.class] ? v : @{}; }
static NSArray *list(id v) { return [v isKindOfClass:NSArray.class] ? v : @[]; }
static double num(id v) { return [v isKindOfClass:NSNumber.class] ? [v doubleValue] : 0; }

static NSString *cut(NSString *s, NSUInteger max) {
    s = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return s.length <= max ? s : [[s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:max].location] stringByAppendingString:@"…"];
}

/// What a tool works on: the first of its arguments that says so.
static NSString *object_of(id input) {
    if ([input isKindOfClass:NSString.class]) {
        NSData *d = [input dataUsingEncoding:NSUTF8StringEncoding];
        id inside = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if (!inside) return cut(input, ON_MAX);
        input = inside;
    }
    NSDictionary *a = dict(input);
    for (NSString *key in @[ @"file_path", @"filePath", @"path", @"TargetFile", @"AbsolutePath", @"notebook_path", @"command", @"cmd", @"CommandLine", @"pattern", @"query", @"Query", @"url", @"Url", @"description", @"prompt" ]) {
        id v = a[key];
        if ([v isKindOfClass:NSArray.class]) v = [v componentsJoinedByString:@" "];
        if (str(v).length) return cut(v, ON_MAX);
    }
    return @"";
}

/// A question on the agent's own screen, for the notch to show. It is answered there.
static NSDictionary *question_from(NSDictionary *input) {
    NSDictionary *q = dict(list(input[@"questions"]).firstObject);
    if (!q.count) q = input;
    NSMutableArray *choices = [NSMutableArray array];
    for (id o in list(q[@"options"])) [choices addObject:cut(str(dict(o)[@"label"]).length ? dict(o)[@"label"] : str(o), 120)];
    return @{ @"id" : @"screen", @"kind" : @"screen", @"text" : cut(str(q[@"question"]), 600), @"more" : @"", @"choices" : choices, @"until" : @0, @"many" : @NO };
}

// ---------------------------------------------------------------- one line of each journal

static void hear_claude(NSDictionary *o, NSMutableDictionary *s) {
    NSString *type = str(o[@"type"]);
    if ([type isEqual:@"ai-title"]) { for (id v in o.allValues) if (str(v).length > 8 && ![v isEqual:o[@"sessionId"]] && ![v isEqual:type]) s[@"title"] = cut(v, ON_MAX); return; }
    if ([o[@"isSidechain"] isEqual:@YES]) return;
    if ([type isEqual:@"system"] && [o[@"subtype"] isEqual:@"turn_duration"]) { s[@"tool"] = s[@"on"] = @""; [s removeObjectForKey:@"ask"]; return; }
    NSDictionary *m = dict(o[@"message"]);
    if ([type isEqual:@"user"]) { [s removeObjectForKey:@"ask"]; if ([m[@"content"] isKindOfClass:NSString.class]) s[@"said"] = @""; return; }
    if (![type isEqual:@"assistant"]) return;
    for (id one in list(m[@"content"])) {
        NSDictionary *b = dict(one);
        NSString *kind = str(b[@"type"]);
        if ([kind isEqual:@"text"] && str(b[@"text"]).length) { s[@"said"] = cut(b[@"text"], SAID_MAX); s[@"tool"] = s[@"on"] = @""; }
        else if ([kind isEqual:@"thinking"]) { s[@"tool"] = @"thinking"; s[@"on"] = @""; }
        else if ([kind isEqual:@"tool_use"]) {
            s[@"tool"] = str(b[@"name"]);
            s[@"on"] = object_of(b[@"input"]);
            if ([b[@"name"] isEqual:@"AskUserQuestion"]) s[@"ask"] = question_from(dict(b[@"input"]));
        }
    }
}

static void hear_codex(NSDictionary *o, NSMutableDictionary *s) {
    NSDictionary *p = dict(o[@"payload"]);
    NSString *kind = str(p[@"type"]);
    if ([kind isEqual:@"function_call"] || [kind isEqual:@"custom_tool_call"]) { s[@"tool"] = str(p[@"name"]); s[@"on"] = object_of(p[@"arguments"] ?: p[@"input"]); }
    else if ([kind isEqual:@"reasoning"]) { s[@"tool"] = @"thinking"; s[@"on"] = @""; }
    else if ([kind isEqual:@"message"] && [p[@"role"] isEqual:@"assistant"]) { for (id b in list(p[@"content"])) if (str(dict(b)[@"text"]).length) { s[@"said"] = cut(dict(b)[@"text"], SAID_MAX); s[@"tool"] = s[@"on"] = @""; } }
    else if ([kind isEqual:@"task_complete"] || [kind isEqual:@"turn_aborted"]) { s[@"tool"] = s[@"on"] = @""; if (str(p[@"last_agent_message"]).length) s[@"said"] = cut(p[@"last_agent_message"], SAID_MAX); }
    else if ([kind isEqual:@"token_count"]) {
        NSDictionary *i = dict(p[@"info"]);
        double room = num(i[@"model_context_window"]), used = num(dict(i[@"last_token_usage"])[@"total_tokens"]);
        if (room > 0) s[@"full"] = @(MIN(100, 100 * used / room));
    }
}

/// omp and Pi write the same journal.
static void hear_pi(NSDictionary *o, NSMutableDictionary *s) {
    NSString *type = str(o[@"type"]);
    if (([type isEqual:@"title"] || [type isEqual:@"title_change"]) && str(o[@"title"]).length) { s[@"title"] = cut(o[@"title"], ON_MAX); return; }
    NSDictionary *m = dict(o[@"message"]);
    if (![type isEqual:@"message"]) return;
    if ([m[@"role"] isEqual:@"user"]) { s[@"said"] = @""; return; }
    if (![m[@"role"] isEqual:@"assistant"]) return;
    for (id one in list(m[@"content"])) {
        NSDictionary *b = dict(one);
        if ([b[@"type"] isEqual:@"text"] && str(b[@"text"]).length) { s[@"said"] = cut(b[@"text"], SAID_MAX); s[@"tool"] = s[@"on"] = @""; }
        else if ([b[@"type"] isEqual:@"toolCall"]) { s[@"tool"] = str(b[@"name"]); s[@"on"] = object_of(b[@"arguments"]); }
    }
}

static void hear_agy(NSDictionary *o, NSMutableDictionary *s) {
    if ([o[@"type"] isEqual:@"USER_INPUT"]) { s[@"said"] = @""; [s removeObjectForKey:@"ask"]; return; }
    if (![o[@"type"] isEqual:@"PLANNER_RESPONSE"]) return;
    [s removeObjectForKey:@"ask"];
    if (str(o[@"content"]).length) { s[@"said"] = cut(o[@"content"], SAID_MAX); s[@"tool"] = s[@"on"] = @""; }
    for (id one in list(o[@"tool_calls"])) {
        NSDictionary *c = dict(one);
        s[@"tool"] = str(c[@"name"]);
        s[@"on"] = object_of(c[@"args"]);
        if ([c[@"name"] isEqual:@"ask_question"]) s[@"ask"] = question_from(dict(c[@"args"]));
    }
}

// ---------------------------------------------------------------- finding the journal

/// The first file that `pid` holds open and that `fits`.
static NSString *open_file(pid_t pid, BOOL (^fits)(NSString *path)) {
    int size = pid > 0 ? proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0) : 0;
    if (size <= 0) return nil;
    struct proc_fdinfo *fds = malloc((size_t)size);
    int n = fds ? proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, size) / (int)sizeof *fds : 0;
    NSString *found = nil;
    for (int i = 0; i < n && !found; i++) {
        struct vnode_fdinfowithpath v;
        if (fds[i].proc_fdtype != PROX_FDTYPE_VNODE || proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDVNODEPATHINFO, &v, sizeof v) != (int)sizeof v) continue;
        NSString *path = @(v.pvip.vip_path);
        if (path && fits(path)) found = path;
    }
    free(fds);
    return found;
}

/// The journal in `folder` written to last, unless that was before the agent began.
static NSString *newest(NSString *folder, long long born) {
    NSString *best = nil;
    long long when = born;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        struct stat st;
        NSString *path = [folder stringByAppendingPathComponent:name];
        if (![name hasSuffix:@".jsonl"] || stat(path.fileSystemRepresentation, &st) != 0) continue;
        long long at = st.st_mtimespec.tv_sec * 1000LL;
        if (at >= when) { when = at; best = path; }
    }
    return best;
}

/// `s` with everything but letters and digits turned into dashes.
static NSString *dashed(NSString *s) { return [s stringByReplacingOccurrencesOfString:@"[^A-Za-z0-9]" withString:@"-" options:NSRegularExpressionSearch range:NSMakeRange(0, s.length)]; }

static NSString *journal_of(NSString *agent, NSString *cwd, pid_t pid, long long born) {
    NSString *home = NSHomeDirectory();
    if ([agent isEqual:@"claude"]) {
        NSString *folder = [home stringByAppendingPathComponent:[@".claude/projects/" stringByAppendingString:dashed(cwd)]];
        NSData *d = pid > 0 ? [NSData dataWithContentsOfFile:[home stringByAppendingPathComponent:[NSString stringWithFormat:@".claude/sessions/%d.json", pid]]] : nil;
        NSString *sid = d ? str(dict([NSJSONSerialization JSONObjectWithData:d options:0 error:nil])[@"sessionId"]) : @"";
        NSString *path = [folder stringByAppendingPathComponent:[sid stringByAppendingString:@".jsonl"]];
        return sid.length && [NSFileManager.defaultManager fileExistsAtPath:path] ? path : newest(folder, born);
    }
    if ([agent isEqual:@"codex"]) return open_file(pid, ^BOOL(NSString *p) { return [p containsString:@"/sessions/"] && [p.lastPathComponent hasPrefix:@"rollout-"]; });
    if ([agent isEqual:@"omp"] || [agent isEqual:@"pi"]) {
        NSString *path = open_file(pid, ^BOOL(NSString *p) { return [p containsString:@"/agent/sessions/"] && [p hasSuffix:@".jsonl"]; });
        if (path) return path;
        NSString *slash = [cwd stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        NSString *name = [cwd hasPrefix:[home stringByAppendingString:@"/"]] ? [slash substringFromIndex:home.length] : [NSString stringWithFormat:@"-%@--", slash];
        return newest([home stringByAppendingPathComponent:[NSString stringWithFormat:@".%@/agent/sessions/%@", agent, name]], born);
    }
    if ([agent isEqual:@"agy"] || [agent isEqual:@"antigravity"]) {
        NSString *held = open_file(pid, ^BOOL(NSString *p) { return [p containsString:@"antigravity-cli/"] && ([p hasSuffix:@".lock"] || [p containsString:@"/conversations/"]) && p.lastPathComponent.stringByDeletingPathExtension.length > 30; });
        NSString *ident = held.lastPathComponent.stringByDeletingPathExtension;
        return ident ? [home stringByAppendingPathComponent:[NSString stringWithFormat:@".gemini/antigravity-cli/brain/%@/.system_generated/logs/transcript.jsonl", ident]] : nil;
    }
    return nil;
}

// ---------------------------------------------------------------- reading

/// Reads what was added to the journal since `at`. Returns the state after it and where to go on.
static NSDictionary *read_on(NSString *path, off_t *at, NSString *agent, NSDictionary *before) {
    NSMutableDictionary *s = [before mutableCopy] ?: [NSMutableDictionary dictionary];
    struct stat st;
    if (!path || stat(path.fileSystemRepresentation, &st) != 0) return s;
    if (st.st_size < *at) *at = 0;       // begun anew
    BOOL whole = st.st_size - *at <= TAIL;
    off_t from = whole ? *at : st.st_size - TAIL;
    NSFileHandle *f = [NSFileHandle fileHandleForReadingAtPath:path];
    if (![f seekToOffset:(unsigned long long)from error:nil]) return s;
    NSData *d = [f readDataUpToLength:(NSUInteger)TAIL error:nil];
    const char *b = d.bytes, *end = b + d.length, *p = b;
    if (!whole) { p = memchr(b, '\n', d.length); p = p ? p + 1 : end; }
    void (*hear)(NSDictionary *, NSMutableDictionary *) = [agent isEqual:@"claude"] ? hear_claude : [agent isEqual:@"codex"] ? hear_codex : [agent isEqual:@"omp"] || [agent isEqual:@"pi"] ? hear_pi : hear_agy;
    while (p < end) {
        const char *nl = memchr(p, '\n', (size_t)(end - p));
        if (!nl) break;                  // the line is still being written
        @autoreleasepool {
            id o = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:(void *)p length:(NSUInteger)(nl - p) freeWhenDone:NO] options:0 error:nil];
            if ([o isKindOfClass:NSDictionary.class]) hear(o, s);
        }
        p = nl + 1;
    }
    *at = from + (p - b);
    return s;
}

/// OpenCode keeps everything in a database: the last message of the newest conversation in `cwd`.
static NSDictionary *read_opencode(NSString *cwd) {
    static int (*open_v2)(const char *, sqlite3 **, int, const char *);
    static int (*prepare)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
    static int (*bind)(sqlite3_stmt *, int, const char *, int, void (*)(void *));
    static int (*step)(sqlite3_stmt *);
    static const unsigned char *(*text)(sqlite3_stmt *, int);
    static int (*finalize)(sqlite3_stmt *);
    static int (*close_db)(sqlite3 *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *lib = dlopen("/usr/lib/libsqlite3.dylib", RTLD_LAZY);
        if (!lib) return;
        *(void **)&open_v2 = dlsym(lib, "sqlite3_open_v2"); *(void **)&prepare = dlsym(lib, "sqlite3_prepare_v2"); *(void **)&bind = dlsym(lib, "sqlite3_bind_text"); *(void **)&step = dlsym(lib, "sqlite3_step");
        *(void **)&text = dlsym(lib, "sqlite3_column_text"); *(void **)&finalize = dlsym(lib, "sqlite3_finalize"); *(void **)&close_db = dlsym(lib, "sqlite3_close");
    });
    NSMutableDictionary *s = [NSMutableDictionary dictionary];
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@".local/share/opencode/opencode.db"];
    sqlite3 *db = NULL;
    if (!open_v2 || !prepare || !bind || !step || !text || !finalize || !close_db || open_v2(path.fileSystemRepresentation, &db, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) { if (db && close_db) close_db(db); return s; }
    sqlite3_stmt *q = NULL;
    // Newer versions keep what a message is made of in rows of its own, older ones inside the message.
#define LAST_MESSAGE "FROM session_message m JOIN session_v2 s ON s.id = m.session_id WHERE s.id = (SELECT id FROM session_v2 WHERE directory = ?1 AND parent_id IS NULL ORDER BY time_updated DESC LIMIT 1) AND m.type = 'assistant' ORDER BY m.seq DESC LIMIT 1"
    static const char PARTS[] = "SELECT m.data, s.title, (SELECT json_group_array(json(p.data)) FROM (SELECT data FROM session_part WHERE message_id = m.id ORDER BY ordinal) p) " LAST_MESSAGE;
    static const char WHOLE[] = "SELECT m.data, s.title, NULL " LAST_MESSAGE;
    if ((prepare(db, PARTS, -1, &q, NULL) == SQLITE_OK || prepare(db, WHOLE, -1, &q, NULL) == SQLITE_OK) && bind(q, 1, cwd.UTF8String, -1, SQLITE_TRANSIENT) == SQLITE_OK && step(q) == SQLITE_ROW) {
        const char *data = (const char *)text(q, 0), *title = (const char *)text(q, 1), *rows = (const char *)text(q, 2);
        NSDictionary *o = data ? dict([NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:data length:strlen(data)] options:0 error:nil]) : @{};
        if (title) s[@"title"] = cut(@(title) ?: @"", ON_MAX);
        NSArray *parts = rows ? list([NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:rows length:strlen(rows)] options:0 error:nil]) : @[];
        for (id one in parts.count ? parts : list(o[@"content"])) {
            NSDictionary *b = dict(one), *state = dict(b[@"state"]);
            if ([b[@"type"] isEqual:@"text"] && str(b[@"text"]).length) { s[@"said"] = cut(b[@"text"], SAID_MAX); s[@"tool"] = s[@"on"] = @""; }
            else if ([b[@"type"] isEqual:@"tool"]) {
                s[@"tool"] = str(b[@"name"]);
                s[@"on"] = object_of(state[@"input"]);
                if ([b[@"name"] isEqual:@"question"] && [state[@"status"] isEqual:@"running"]) s[@"ask"] = question_from(dict(state[@"input"]));
            }
        }
        if ([o[@"finish"] isEqual:@"stop"]) s[@"tool"] = s[@"on"] = @"";
    }
    if (q) finalize(q);
    close_db(db);
    return s;
}

void steps_fill(NSMutableDictionary *v, pid_t pid, long long born) {
    static NSSet *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        known = [NSSet setWithArray:@[ @"claude", @"codex", @"omp", @"pi", @"agy", @"antigravity", @"opencode" ]];
        g_diaries = [NSMutableDictionary dictionary];
        g_reader = dispatch_queue_create("bloodynotch.steps", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    });
    NSString *agent = v[@"name"], *cwd = str(v[@"cwd"]), *ident = v[@"id"];
    if (![known containsObject:agent] || !cwd.length) return;
    NTDiary *d = g_diaries[ident];
    if (!d) {
        if (g_diaries.count > 60) [g_diaries removeAllObjects];
        g_diaries[ident] = d = [[NTDiary alloc] init];
    }
    long long wrote = [v[@"wrote"] longLongValue], ms = (long long)(NSDate.date.timeIntervalSince1970 * 1000);
    if (!d.busy && wrote != d.wrote) {
        d.wrote = wrote;
        d.busy = YES;
        // A new conversation in the same terminal has a journal of its own.
        BOOL seek = !d.path || ms - d.sought > 10000;
        if (seek) d.sought = ms;
        NSString *old = d.path;
        NSDictionary *before = d.now;
        off_t from = d.at;
        dispatch_async(g_reader, ^{ @autoreleasepool {
            NSString *path = seek ? journal_of(agent, cwd, pid, born) ?: old : old;
            off_t at = [path isEqual:old] ? from : 0;
            NSDictionary *now = [agent isEqual:@"opencode"] ? read_opencode(cwd) : read_on(path, &at, agent, [path isEqual:old] ? before : nil);
            dispatch_async(dispatch_get_main_queue(), ^{
                d.busy = NO;
                d.path = path;
                d.at = at;
                if ([d.now isEqual:now]) return;
                d.now = now;
                pulse_soon();
            });
        } });
    }
    [v addEntriesFromDictionary:d.now ?: @{}];
}
