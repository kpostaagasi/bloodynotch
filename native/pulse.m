// Who is alive in the terminals. Once a second this looks at when each terminal was last written to
// and last typed into; now and then at which program runs in front of it. What that means is decided
// in pulse.blood. Nothing is read from the terminals themselves; herdr.m, steps.m and hermes.m add what
// Herdr Core, the agents' own journals and Hermes know.

#import "nt.h"
#import <ApplicationServices/ApplicationServices.h>
#include <dlfcn.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <sys/stat.h>
#include <sys/sysctl.h>

/// Seconds between two looks at the process table.
static const unsigned SCAN_EVERY = 3;
/// An app counts as busy above this share of one core.
static const double BUSY = 0.18;
/// Looks without news after which Blood is left in peace.
static const unsigned QUIET_LOOKS = 12;

/// A terminal or an app somebody works in.
@interface NTSpot : NSObject
@property (nonatomic, copy) NSString *ident, *name, *cwd, *path, *says;
@property (nonatomic, assign) pid_t pid;          // of the app its window belongs to
@property (nonatomic, assign) pid_t own;          // of the program in it
@property (nonatomic, assign) long long wrote, read, born;
@property (nonatomic, copy) NSArray<NSNumber *> *group;   // processes of an app
@property (nonatomic, assign) uint64_t spent;             // their processor time at the last look
@end
@implementation NTSpot
@end

static BOOL g_on;
static NSSet<NSString *> *g_agents, *g_screens, *g_agent_apps, *g_shells, *g_watched;
static NSMutableDictionary<NSString *, NTSpot *> *g_spots;
static NSMutableDictionary<NSNumber *, NSMutableArray<NSString *> *> *g_tabs;   // app -> its terminals
static NSMutableDictionary<NSNumber *, NSArray *> *g_names;   // process -> its start, its name
static dispatch_source_t g_timer;
static unsigned g_look, g_quiet;
static BOOL g_rescan;                              // somebody new is waited for
static NSString *g_last;

static long long ms_now(void) { return (long long)(NSDate.date.timeIntervalSince1970 * 1000); }

// ---------------------------------------------------------------- processes

static struct kinfo_proc *g_table;
static size_t g_count;

static void read_table(void) {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) != 0) return;
    size += size / 8;
    g_table = reallocf(g_table, size);
    g_count = g_table && sysctl(mib, 3, g_table, &size, NULL, 0) == 0 ? size / sizeof *g_table : 0;
}

static struct kinfo_proc *entry(pid_t pid) {
    for (size_t i = 0; i < g_count; i++) if (g_table[i].kp_proc.p_pid == pid) return &g_table[i];
    return NULL;
}

/// The last part of a path, without the ending of a script and without the dash of a login shell.
static NSString *bare(NSString *path) {
    NSString *s = path.lastPathComponent.lowercaseString;
    if ([s hasPrefix:@"-"]) s = [s substringFromIndex:1];
    return [@[ @"js", @"mjs", @"cjs", @"ts", @"py" ] containsObject:s.pathExtension] ? s.stringByDeletingPathExtension : s;
}

/// What a shell is running: the name of its script, "command" for `sh -c`, or its own name when it
/// waits at the prompt.
static NSString *name_of_shell(NSString *shell, NSArray<NSString *> *args) {
    NSSet *with_value = [NSSet setWithArray:@[ @"--rcfile", @"--init-file", @"--init-command", @"-C", @"-o", @"+o", @"-O" ]];
    for (NSUInteger i = 1; i < args.count; i++) {
        NSString *a = args[i];
        if ([with_value containsObject:a]) { i++; continue; }
        if (![a hasPrefix:@"-"] && ![a hasPrefix:@"+"]) return a.length ? [@"script " stringByAppendingString:bare(a)] : shell;
        if (![a hasPrefix:@"--"] && [a hasSuffix:@"c"]) return @"command";
    }
    return shell;
}

/// What a program goes by: the name it was started under, or its script when an interpreter runs it.
static NSString *name_from(NSArray<NSString *> *args, const char *comm) {
    NSString *first = args.count ? bare(args[0]) : @(comm).lowercaseString;
    if (args.count < 2 || [g_agents containsObject:first]) return first;
    if ([g_shells containsObject:first]) return name_of_shell(first, args);
    BOOL runs = NO;
    for (NSString *p in @[ @"node", @"bun", @"deno", @"python", @"ruby", @"uv", @"npx", @"npm" ]) if ([first hasPrefix:p]) runs = YES;
    if (!runs) return first;
    for (NSUInteger i = 1; i < args.count && i < 6; i++) {
        if ([args[i] containsString:@"hermes_cli"]) return @"hermes";
        if ([args[i] hasPrefix:@"-"]) continue;
        NSString *script = bare(args[i]);
        if ([g_agents containsObject:script]) return script;
    }
    return first;
}

/// When a process began. Together with its number that tells it from every other one.
static NSNumber *start_of(struct kinfo_proc *p) { return @(p->kp_proc.p_starttime.tv_sec * 1000000LL + p->kp_proc.p_starttime.tv_usec); }

static NSString *program(struct kinfo_proc *p) {
    pid_t pid = p->kp_proc.p_pid;
    NSNumber *start = start_of(p);
    // A program can turn into another one, so names are looked up again after a while.
    NSArray *known = g_names[@(pid)];
    if ([known[0] isEqual:start] && g_look - [known[2] unsignedIntValue] < 30) return known[1];
    static char *raw;
    static const size_t CAP = 1 << 20;
    if (!raw) raw = malloc(CAP);
    int mib[3] = { CTL_KERN, KERN_PROCARGS2, pid };
    size_t size = CAP;
    NSMutableArray<NSString *> *args = [NSMutableArray array];
    if (raw && sysctl(mib, 3, raw, &size, NULL, 0) == 0 && size > sizeof(int)) {
        int argc = 0;
        memcpy(&argc, raw, sizeof argc);
        const char *at = raw + sizeof argc, *end = raw + size;
        while (at < end && *at) at++;       // the path it was run from
        while (at < end && !*at) at++;
        for (int i = 0; i < argc && i < 8 && at < end; i++) {
            size_t len = strnlen(at, (size_t)(end - at));
            NSString *a = [[NSString alloc] initWithBytes:at length:MIN(len, 600u) encoding:NSUTF8StringEncoding];
            [args addObject:a ?: @""];
            at += len + 1;
        }
    }
    NSString *name = name_from(args, p->kp_proc.p_comm);
    g_names[@(pid)] = @[ start, name, @(g_look) ];
    return name;
}

static NSString *folder(pid_t pid) {
    struct proc_vnodepathinfo v;
    return proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &v, sizeof v) == (int)sizeof v ? (@(v.pvi_cdir.vip_path) ?: @"") : @"";
}

/// The app a process was started from, nil when it has none. `inner` turns true below Herdr Core,
/// which reports its own sessions.
static NSRunningApplication *app_above(pid_t pid, BOOL *inner) {
    for (int depth = 0; depth < 24 && pid > 1; depth++) {
        struct kinfo_proc *p = entry(pid);
        if (!p) return nil;
        if (strncmp(p->kp_proc.p_comm, "herdr-core", 10) == 0 && depth > 0) *inner = YES;
        NSRunningApplication *a = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        if (a.bundleURL && a.activationPolicy != NSApplicationActivationPolicyProhibited) return a;
        pid = p->kp_eproc.e_ppid;
    }
    return nil;
}

// ---------------------------------------------------------------- terminals

static NTSpot *spot(NSString *ident) {
    NTSpot *s = g_spots[ident];
    if (!s) {
        s = [[NTSpot alloc] init];
        s.ident = ident;
        g_spots[ident] = s;
    }
    return s;
}

/// When a terminal was last written to and last typed into, in Unix milliseconds.
static BOOL times(NSString *tty, long long *wrote, long long *read) {
    struct stat st;
    if (stat([@"/dev/" stringByAppendingString:tty].fileSystemRepresentation, &st) != 0) return NO;
    *wrote = st.st_mtimespec.tv_sec * 1000LL + st.st_mtimespec.tv_nsec / 1000000;
    *read = st.st_atimespec.tv_sec * 1000LL + st.st_atimespec.tv_nsec / 1000000;
    return YES;
}

static void look_at(NTSpot *s) {
    long long wrote, read;
    if (!times(s.ident, &wrote, &read)) return;
    s.wrote = wrote;
    s.read = read;
}

/// Whether no other terminal of the same app has been typed into since.
static BOOL last_typed(NTSpot *s) {
    for (NSString *tty in g_tabs[@(s.pid)]) {
        long long wrote, read;
        if (![tty isEqual:s.ident] && times(tty, &wrote, &read) && read > s.read) return NO;
    }
    return YES;
}

/// Every terminal with a program in front: its process, the name of that program and the terminal.
static NSDictionary<NSString *, NSArray *> *terminals(void) {
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    for (size_t i = 0; i < g_count; i++) {
        struct kinfo_proc *p = &g_table[i];
        if (p->kp_eproc.e_tdev == NODEV || p->kp_eproc.e_pgid != p->kp_eproc.e_tpgid || p->kp_proc.p_stat == SZOMB) continue;
        char *dev = devname(p->kp_eproc.e_tdev, S_IFCHR);
        if (!dev || dev[0] == '?') continue;
        NSString *tty = @(dev), *name = program(p);
        NSArray *had = found[tty];
        // The leader of the group speaks for it, unless an agent is hiding behind a wrapper.
        BOOL agent = [g_agents containsObject:name], leads = p->kp_proc.p_pid == p->kp_eproc.e_pgid;
        if (!had || agent || (leads && ![g_agents containsObject:had[1]])) found[tty] = @[ @(p->kp_proc.p_pid), name, @(p->kp_proc.p_starttime.tv_sec * 1000LL) ];
    }
    return found;
}

static void fill(NTSpot *s, NSArray *front, NSRunningApplication *app) {
    NSString *name = front[1];
    BOOL shell = [g_shells containsObject:name];
    s.name = shell ? @"" : name;
    s.born = [front[2] longLongValue];
    s.own = [front[0] intValue];
    s.cwd = folder(s.own);
    s.pid = app.processIdentifier > 0 ? app.processIdentifier : 0;
    s.path = app.bundleURL.path ?: @"";
    // A command is over when the prompt returns. Agents and far-away screens only fall silent.
    s.says = shell ? @"still" : [g_agents containsObject:name] || [g_screens containsObject:name] ? @"" : @"working";
}

// ---------------------------------------------------------------- apps

static uint64_t time_spent(NSArray<NSNumber *> *group) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    uint64_t sum = 0;
    for (NSNumber *n in group) {
        struct rusage_info_v2 u;
        if (proc_pid_rusage(n.intValue, RUSAGE_INFO_V2, (rusage_info_t *)&u) == 0) sum += u.ri_user_time + u.ri_system_time;
    }
    return sum * tb.numer / tb.denom;
}

/// The process macOS holds responsible for this one. That stays the same and asking is slow, so each
/// is asked about once.
static pid_t owner(struct kinfo_proc *p) {
    static pid_t (*responsible)(pid_t);
    static NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *known;   // process -> its start, its owner
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        responsible = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
        known = [NSMutableDictionary dictionary];
    });
    if (!responsible) return 0;
    if (known.count > 5000) [known removeAllObjects];
    NSNumber *pid = @(p->kp_proc.p_pid), *start = start_of(p);
    NSArray<NSNumber *> *had = known[pid];
    if (![had[0] isEqual:start]) known[pid] = had = @[ start, @(responsible(pid.intValue)) ];
    return had[1].intValue;
}

/// The app's own process and every helper macOS counts as its.
static NSArray<NSNumber *> *helpers(pid_t app) {
    NSMutableArray *out = [NSMutableArray array];
    uid_t me = getuid();
    for (size_t i = 0; i < g_count; i++) {
        struct kinfo_proc *p = &g_table[i];
        if (p->kp_eproc.e_ucred.cr_uid != me) continue;
        if (p->kp_proc.p_pid == app || p->kp_eproc.e_ppid == app || owner(p) == app) [out addObject:@(p->kp_proc.p_pid)];
    }
    return out;
}

/// The running apps that agents live in. Going through all apps is slow, so this is only done after
/// one has come or gone.
static NSArray<NSRunningApplication *> *agent_apps(void) {
    static NSArray<NSRunningApplication *> *found;
    static BOOL stale = YES;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSNotificationName name in @[ NSWorkspaceDidLaunchApplicationNotification, NSWorkspaceDidTerminateApplicationNotification ])
            [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { (void)n; stale = YES; }];
    });
    if (!stale) return found;
    stale = NO;
    NSMutableArray *all = [NSMutableArray array];
    for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) if ([g_agent_apps containsObject:app.bundleIdentifier ?: @""]) [all addObject:app];
    return found = all;
}

static void fill_app(NTSpot *s, NSRunningApplication *app) {
    s.name = app.localizedName ?: @"";
    s.cwd = @"";
    s.pid = app.processIdentifier;
    s.path = app.bundleURL.path ?: @"";
    s.says = @"";
    s.born = (long long)(app.launchDate.timeIntervalSince1970 * 1000);
    s.group = helpers(app.processIdentifier);
    s.spent = time_spent(s.group);
}

static void look_at_app(NTSpot *s, double seconds) {
    uint64_t now = time_spent(s.group);
    double share = now > s.spent && seconds > 0 ? (double)(now - s.spent) / 1e9 / seconds : 0;
    s.spent = now;
    long long ms = ms_now();
    if (share >= BUSY) s.wrote = ms;
    // Whoever scrolls and types makes an app busy as well.
    if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier == s.pid
        && CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState, kCGAnyInputEventType) < 1.5) s.read = ms;
}

// ---------------------------------------------------------------- looking

/// Finds the terminals and apps worth looking at.
static void scan(void) {
    read_table();
    NSMutableSet *here = [NSMutableSet set];
    NSDictionary<NSString *, NSArray *> *ttys = terminals();
    g_tabs = [NSMutableDictionary dictionary];
    for (NSString *tty in ttys) {
        BOOL agent = g_on && [g_agents containsObject:ttys[tty][1]];
        BOOL inner = NO;
        NSRunningApplication *app = app_above([ttys[tty][0] intValue], &inner);
        if (app) {
            if (!g_tabs[@(app.processIdentifier)]) g_tabs[@(app.processIdentifier)] = [NSMutableArray array];
            [g_tabs[@(app.processIdentifier)] addObject:tty];
        }
        if (!agent && ![g_watched containsObject:tty]) continue;
        if (inner && herdr_here()) continue;
        fill(spot(tty), ttys[tty], app);
        [here addObject:tty];
    }
    NSMutableDictionary<NSString *, NSRunningApplication *> *apps = [NSMutableDictionary dictionary];
    // The chats of Hermes tell more than how busy its app is.
    if (g_on) for (NSRunningApplication *app in agent_apps()) if (!hermes_linked() || ![app.bundleIdentifier isEqual:@"com.nousresearch.hermes-bundled"]) apps[[NSString stringWithFormat:@"app:%d", app.processIdentifier]] = app;
    for (NSString *ident in g_watched) if ([ident hasPrefix:@"app:"] && !apps[ident]) apps[ident] = [NSRunningApplication runningApplicationWithProcessIdentifier:[ident substringFromIndex:4].intValue];
    for (NSString *ident in apps) {
        fill_app(spot(ident), apps[ident]);
        [here addObject:ident];
    }
    for (NSString *ident in g_spots.allKeys) if (![here containsObject:ident]) [g_spots removeObjectForKey:ident];
    if (g_names.count > 400) [g_names removeAllObjects];
}

static NSMutableDictionary *describe(NTSpot *s) {
    return [@{ @"id" : s.ident, @"name" : s.name ?: @"", @"cwd" : s.cwd ?: @"", @"path" : s.path ?: @"", @"pid" : @(s.pid), @"machine" : @"",
              @"wrote" : @(s.wrote), @"read" : @(s.read), @"born" : @(s.born), @"says" : s.says ?: @"", @"here" : s.group || last_typed(s) ? @YES : @NO } mutableCopy];
}

/// Tells Blood how everybody is. `again` when no terminal has been looked at since the last time.
static void report(BOOL again) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *ident in [g_spots.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NTSpot *s = g_spots[ident];
        NSMutableDictionary *v = describe(s);
        if (!s.group) steps_fill(v, s.own, s.born);
        [all addObject:v];
    }
    if (g_on) { [all addObjectsFromArray:herdr_lives()]; [all addObjectsFromArray:hermes_lives()]; }
    // Blood hears about it while something moves, and long enough afterwards to notice the silence.
    NSString *j = json_text(all);
    BOOL same = [j isEqual:g_last];
    if (same && again) return;
    if (same) { if (++g_quiet > QUIET_LOOKS) return; } else g_quiet = 0;
    g_last = j;
    push_event([(again ? @"again:" : @"pulse:") stringByAppendingString:j]);
}

static void look(void) {
    static CFTimeInterval last;
    CFTimeInterval now = CFAbsoluteTimeGetCurrent();
    double seconds = MIN(5, now - last);
    last = now;
    for (NTSpot *s in g_spots.allValues) if (s.group) look_at_app(s, seconds);
    if (g_look++ % SCAN_EVERY == 0 || g_rescan) scan();
    g_rescan = NO;
    for (NTSpot *s in g_spots.allValues) if (!s.group) look_at(s);
    if (g_on) { herdr_tick(g_agents); hermes_tick(); }
    report(NO);
}

static BOOL g_due;

/// One extra look, so a question does not wait for the next second.
void pulse_soon(void) {
    if (g_due || !g_timer) return;
    g_due = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        g_due = NO;
        if (g_timer) @autoreleasepool { report(YES); }
    });
}

static void keep_looking(void) {
    BOOL want = g_on || g_watched.count > 0;
    if (want == (g_timer != nil)) return;
    if (!want) {
        dispatch_source_cancel(g_timer);
        g_timer = nil;
        [g_spots removeAllObjects];
        herdr_stop();
        g_last = nil;
        push_event(@"pulse:[]");
        return;
    }
    if (!g_spots) { g_spots = [NSMutableDictionary dictionary]; g_names = [NSMutableDictionary dictionary]; }
    g_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(g_timer, dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), NSEC_PER_SEC, 100 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(g_timer, ^{ @autoreleasepool { look(); } });
    dispatch_resume(g_timer);
}

void pulse_names(NSString *lists) {
    NSArray<NSString *> *p = [lists componentsSeparatedByString:@"|"];
    if (p.count < 3) return;
    g_agents = [NSSet setWithArray:[p[0] componentsSeparatedByString:@","]];
    g_screens = [NSSet setWithArray:[p[1] componentsSeparatedByString:@","]];
    g_agent_apps = [NSSet setWithArray:[p[2] componentsSeparatedByString:@","]];
    g_shells = [NSSet setWithArray:@[ @"zsh", @"bash", @"fish", @"sh", @"nu", @"dash", @"tcsh", @"csh", @"ksh", @"elvish", @"xonsh", @"pwsh", @"login" ]];
}

void pulse_run(BOOL on) {
    g_on = on;
    if (!on) herdr_stop();
    keep_looking();
}

void pulse_watch(NSArray<NSString *> *idents) {
    NSSet *next = [NSSet setWithArray:idents ?: @[]];
    if ([next isEqual:g_watched]) return;
    g_watched = next;
    g_rescan = YES;
    g_quiet = 0;
    keep_looking();
}

/// The terminal behind a window of `pid`: of all that belong to that app, the one last typed into.
/// An app without terminals stands for itself.
NSDictionary *pulse_behind(pid_t pid) {
    read_table();
    if (!g_names) g_names = [NSMutableDictionary dictionary];
    NTSpot *best = nil;
    NSDictionary<NSString *, NSArray *> *ttys = terminals();
    for (NSString *tty in ttys) {
        BOOL inner = NO;
        NSRunningApplication *app = app_above([ttys[tty][0] intValue], &inner);
        if (app.processIdentifier != pid) continue;
        NTSpot *s = [[NTSpot alloc] init];
        s.ident = tty;
        fill(s, ttys[tty], app);
        look_at(s);
        if (!best || s.read > best.read) best = s;
    }
    if (!best) {
        NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
        best = [[NTSpot alloc] init];
        best.ident = [NSString stringWithFormat:@"app:%d", pid];
        best.name = app.localizedName ?: @"";
        best.path = app.bundleURL.path ?: @"";
        best.pid = pid;
    }
    return describe(best);
}
