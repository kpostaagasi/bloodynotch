// New versions of the app, through Sparkle. Only the build that is published carries Sparkle and the
// address of the feed (tools/sparkle.sh). Any other build never touches the network.
//
// Sparkle is loaded while running, so building the app needs none of its files. The protocols below
// name the few methods that are used; see SPUUpdater.h, SPUUserDriver.h and SUAppcastItem.h.

#import "nt.h"

@protocol NTSparkleUpdater <NSObject>
- (instancetype)initWithHostBundle:(NSBundle *)host applicationBundle:(NSBundle *)app userDriver:(id)driver delegate:(id)delegate;
- (BOOL)startUpdater:(NSError **)error;
- (void)checkForUpdates;
@property (nonatomic, readonly) BOOL canCheckForUpdates;
@property (nonatomic) BOOL automaticallyChecksForUpdates;
@end

@protocol NTSparkleItem <NSObject>
@property (nonatomic, readonly) NSString *displayVersionString;
@end

/// Sparkle's choices for an update it has found.
typedef NS_ENUM(NSInteger, NTChoice) { NTChoiceSkip, NTChoiceInstall, NTChoiceDismiss };

static id<NTSparkleUpdater> g_updater;
static BOOL g_take;      // the next version found is to be installed

static void tell(NSString *news) { push_event([@"update:" stringByAppendingString:news]); }

/// What Sparkle would show in windows of its own is told to Blood, which draws it in the notch.
@interface NTNews : NSObject
@property (nonatomic, assign) uint64_t size, got;
@property (nonatomic, assign) int shown;
@end

@implementation NTNews

// The Info.plist answers this one, so it is never asked.
- (void)showUpdatePermissionRequest:(id)request reply:(void (^)(id))reply { (void)request; (void)reply; }

- (void)showUserInitiatedUpdateCheckWithCancellation:(void (^)(void))cancellation {
    (void)cancellation;
    tell(@"checking");
}

- (void)showUpdateFoundWithAppcastItem:(id<NTSparkleItem>)item state:(id)state reply:(void (^)(NTChoice))reply {
    (void)state;
    if (g_take) {
        self.size = self.got = 0;
        self.shown = -1;
        tell(@"loading 0");
        reply(NTChoiceInstall);
        return;
    }
    // Nothing is fetched before somebody asks for it. A click looks again and takes what is newest then.
    tell([@"found " stringByAppendingString:item.displayVersionString ?: @""]);
    reply(NTChoiceDismiss);
}

- (void)showUpdateReleaseNotesWithDownloadData:(id)data { (void)data; }
- (void)showUpdateReleaseNotesFailedToDownloadWithError:(NSError *)error { (void)error; }

- (void)showUpdateNotFoundWithError:(NSError *)error acknowledgement:(void (^)(void))done {
    (void)error;
    g_take = NO;
    tell(@"latest");
    done();
}

- (void)showUpdaterError:(NSError *)error acknowledgement:(void (^)(void))done {
    NSLog(@"bloodynotch: update: %@", error);
    g_take = NO;
    tell(@"failed");
    done();
}

- (void)showDownloadInitiatedWithCancellation:(void (^)(void))cancellation { (void)cancellation; }
- (void)showDownloadDidReceiveExpectedContentLength:(uint64_t)length { self.size = length; }

- (void)showDownloadDidReceiveDataOfLength:(uint64_t)length {
    self.got += length;
    int percent = self.size ? (int)MIN(100, self.got * 100 / self.size) : 0;
    if (percent == self.shown) return;
    self.shown = percent;
    tell([NSString stringWithFormat:@"loading %d", percent]);
}

- (void)showDownloadDidStartExtractingUpdate { tell(@"installing"); }
- (void)showExtractionReceivedProgress:(double)progress { (void)progress; }

// Sparkle now asks the app to quit, and quitting brings every window back first.
- (void)showReadyToInstallAndRelaunch:(void (^)(NTChoice))reply { reply(NTChoiceInstall); }
- (void)showInstallingUpdateWithApplicationTerminated:(BOOL)gone retryTerminatingApplication:(void (^)(void))retry { (void)gone; (void)retry; }

- (void)showUpdateInstalledAndRelaunched:(BOOL)relaunched acknowledgement:(void (^)(void))done {
    (void)relaunched;
    done();
}

- (void)dismissUpdateInstallation {}
- (void)showUpdateInFocus {}

@end

void update_run(BOOL daily) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *app = NSBundle.mainBundle;
        if (![app objectForInfoDictionaryKey:@"SUFeedURL"]) return;
        NSBundle *sparkle = [NSBundle bundleWithPath:[app.privateFrameworksPath stringByAppendingPathComponent:@"Sparkle.framework"]];
        Class updater = [sparkle load] ? NSClassFromString(@"SPUUpdater") : Nil;
        if (!updater) { NSLog(@"bloodynotch: update: Sparkle does not load"); return; }
        static NTNews *news;
        news = [[NTNews alloc] init];
        id<NTSparkleUpdater> u = [(id<NTSparkleUpdater>)[updater alloc] initWithHostBundle:app applicationBundle:app userDriver:news delegate:nil];
        u.automaticallyChecksForUpdates = daily;
        NSError *error;
        if (![u startUpdater:&error]) { NSLog(@"bloodynotch: update: %@", error); return; }
        g_updater = u;
        tell(@"ready");
    });
    if (g_updater && g_updater.automaticallyChecksForUpdates != daily) g_updater.automaticallyChecksForUpdates = daily;
}

/// Looks for a new version now. `take` also installs it.
void update_look(BOOL take) {
    if (!g_updater) return;
    if (!g_updater.canCheckForUpdates) { tell(@"failed"); return; }
    g_take = take;
    [g_updater checkForUpdates];
}
