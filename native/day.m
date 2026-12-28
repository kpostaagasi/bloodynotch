// The calendar and the reminders that are due.

#import "nt.h"
#import <EventKit/EventKit.h>

static BOOL g_events_on, g_reminders_on;
static EKEventStore *g_store;
static unsigned g_day_turn;

static BOOL allowed(EKEntityType type) { return [EKEventStore authorizationStatusForEntityType:type] == EKAuthorizationStatusFullAccess; }

static uint64_t color_of(EKCalendar *c) {
    NSColor *k = [c.color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!k) return 0x9a9a9a;
    return ((uint64_t)lround(k.redComponent * 255) << 16) | ((uint64_t)lround(k.greenComponent * 255) << 8) | (uint64_t)lround(k.blueComponent * 255);
}

/// The first video call link in the event.
static NSString *meeting_link(EKEvent *e) {
    static NSRegularExpression *known;
    if (!known) known = [NSRegularExpression regularExpressionWithPattern:
        @"https://(?:[a-z0-9.-]+\\.)?(?:zoom\\.us/(?:j|my|w)/|meet\\.google\\.com/|teams\\.microsoft\\.com/(?:l/meetup-join|meet)/|teams\\.live\\.com/meet/|webex\\.com/|whereby\\.com/|facetime\\.apple\\.com/join)[^\\s<>\"')\\]]*"
                                                                 options:NSRegularExpressionCaseInsensitive error:nil];
    for (NSString *s in @[ e.URL.absoluteString ?: @"", e.location ?: @"", e.notes ?: @"" ]) {
        NSTextCheckingResult *m = [known firstMatchInString:s options:0 range:NSMakeRange(0, s.length)];
        if (m) return [s substringWithRange:m.range];
    }
    return @"";
}

static NSDictionary *plan(NSString *identifier, NSString *title, NSDate *start, NSDate *end, BOOL all_day, BOOL todo, EKCalendar *c, NSString *link) {
    return @{ @"id" : identifier ?: @"", @"title" : title.length ? title : @"Untitled", @"start" : @((long long)start.timeIntervalSince1970), @"end" : @((long long)end.timeIntervalSince1970),
              @"all_day" : @(all_day), @"todo" : @(todo), @"color" : @(color_of(c)), @"link" : link };
}

static void send_day(NSArray *plans) {
    EKEntityType asked = g_events_on || !g_reminders_on ? EKEntityTypeEvent : EKEntityTypeReminder;
    EKAuthorizationStatus status = [EKEventStore authorizationStatusForEntityType:asked];
    int access = status == EKAuthorizationStatusFullAccess ? 1 : status == EKAuthorizationStatusNotDetermined ? 0 : 2;
    NSArray *sorted = [plans sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"start" ascending:YES] ]];
    if (sorted.count > 40) sorted = [sorted subarrayWithRange:NSMakeRange(0, 40)];
    push_event([@"day:" stringByAppendingString:json_text(@{ @"access" : @(access), @"plans" : sorted })]);
}

/// Reads today and the week after it.
static void read_day(void) {
    unsigned turn = ++g_day_turn;
    NSMutableArray *plans = [NSMutableArray array];
    NSDate *today = [NSCalendar.currentCalendar startOfDayForDate:NSDate.date];
    NSDate *tomorrow = [NSCalendar.currentCalendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:today options:0];
    if (g_events_on && allowed(EKEntityTypeEvent)) {
        NSDate *until = [NSCalendar.currentCalendar dateByAddingUnit:NSCalendarUnitDay value:8 toDate:today options:0];
        for (EKEvent *e in [g_store eventsMatchingPredicate:[g_store predicateForEventsWithStartDate:today endDate:until calendars:nil]]) {
            BOOL declined = NO;
            for (EKParticipant *p in e.attendees) if (p.isCurrentUser && p.participantStatus == EKParticipantStatusDeclined) declined = YES;
            if (!declined && e.status != EKEventStatusCanceled) [plans addObject:plan(e.eventIdentifier, e.title, e.startDate, e.endDate, e.allDay, NO, e.calendar, meeting_link(e))];
        }
    }
    if (!(g_reminders_on && allowed(EKEntityTypeReminder))) { send_day(plans); return; }
    NSPredicate *due = [g_store predicateForIncompleteRemindersWithDueDateStarting:nil ending:tomorrow calendars:nil];
    [g_store fetchRemindersMatchingPredicate:due completion:^(NSArray<EKReminder *> *found) {
        NSMutableArray *todo = [NSMutableArray array];
        for (EKReminder *r in found) {
            NSDate *when = [NSCalendar.currentCalendar dateFromComponents:r.dueDateComponents];
            if (when) [todo addObject:plan(r.calendarItemIdentifier, r.title, when, when, r.dueDateComponents.hour == NSDateComponentUndefined, YES, r.calendar, @"")];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (turn != g_day_turn) return;
            [plans addObjectsFromArray:todo];
            send_day(plans);
        });
    }];
}

void day_run(BOOL events, BOOL reminders) {
    BOOL same = events == g_events_on && reminders == g_reminders_on && g_store;
    g_events_on = events;
    g_reminders_on = reminders;
    if (same || (!events && !reminders && !g_store)) return;
    if (!g_store) {
        g_store = [[EKEventStore alloc] init];
        void (^again)(NSNotification *) = ^(NSNotification *n) { (void)n; if (g_events_on || g_reminders_on) read_day(); };
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        for (NSNotificationName name in @[ EKEventStoreChangedNotification, NSCalendarDayChangedNotification, NSSystemTimeZoneDidChangeNotification ])
            [nc addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:again];
    }
    read_day();
}

/// Asks for access, or opens System Settings when it was refused before.
void day_ask(BOOL reminders) {
    EKEntityType type = reminders ? EKEntityTypeReminder : EKEntityTypeEvent;
    EKAuthorizationStatus status = [EKEventStore authorizationStatusForEntityType:type];
    if (status == EKAuthorizationStatusFullAccess) return;
    if (status != EKAuthorizationStatusNotDetermined) {
        NSString *pane = reminders ? @"Privacy_Reminders" : @"Privacy_Calendars";
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[@"x-apple.systempreferences:com.apple.preference.security?" stringByAppendingString:pane]]];
        return;
    }
    void (^answered)(BOOL, NSError *) = ^(BOOL granted, NSError *error) {
        (void)granted; (void)error;
        dispatch_async(dispatch_get_main_queue(), ^{ read_day(); });
    };
    if (!g_store) g_store = [[EKEventStore alloc] init];
    if (reminders) [g_store requestFullAccessToRemindersWithCompletion:answered];
    else [g_store requestFullAccessToEventsWithCompletion:answered];
}

void day_done(NSString *identifier) {
    EKCalendarItem *item = [g_store calendarItemWithIdentifier:identifier];
    if (![item isKindOfClass:EKReminder.class]) return;
    ((EKReminder *)item).completed = YES;
    NSError *error = nil;
    if (![g_store saveReminder:(EKReminder *)item commit:YES error:&error]) NSLog(@"bloodynotch: reminder: %@", error.localizedDescription);
}
