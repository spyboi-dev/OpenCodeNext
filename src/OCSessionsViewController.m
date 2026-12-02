// OCSessionsViewController - list of OpenCode sessions from the in-app engine.
// OpenCode Mobile's home list, natively: rows with title, relative
// time and model, a Working mark on sessions the agent is busy in,
// grouped Today / Earlier, a search field over titles, + starts a
// new thread. Tapping a thread opens the chat (OCChatViewController),
// which talks directly to our OpenCode server on 4096.
#import "OCSessionsViewController.h"
#import "OCChatViewController.h"
#import "OCTheme.h"
#import "OCEngineViewController.h"
#import "OCServerClient.h"
#import "OCSettings.h"
#import "OCEngine.h"

@interface OCSessionsViewController () <UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *sessions;
@property (nonatomic, strong) NSArray *sectionTitles; // @"Today", @"Earlier" (only the non-empty ones)
@property (nonatomic, strong) NSArray *sectionedSessions; // parallel arrays of session dicts
@property (nonatomic, strong) UILabel *greetingLabel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UIRefreshControl *refreshControl;
@property (nonatomic, strong, nullable) id engineStateToken;
@property (nonatomic, copy, nullable) NSString *searchText;
@property (nonatomic, assign) BOOL listLoadFailed;
@property (nonatomic, assign) BOOL sessionsFetchInFlight;
@property (nonatomic, assign) BOOL sessionsRetryPending;
@property (nonatomic, assign) NSTimeInterval sessionsBackoff;
// Sessions the user swiped away whose server delete has not
// landed yet. Refresh results filter these out so a row never
// resurrects while its delete retries in the background.
@property (nonatomic, strong) NSMutableSet<NSString *> *pendingDeleteIDs;
// A status line that outranks the engine state (delete
// progress, refresh retrying, delete failure) until the next
// successful refresh clears it.
@property (nonatomic, copy, nullable) NSString *statusOverride;
@end

// Relative time, t3code's way ("2m ago", "3h ago", "Yesterday").
// The server's time.created is epoch milliseconds.
static NSString *OCRelativeTime(NSNumber *createdMs) {
    if (![createdMs isKindOfClass:[NSNumber class]] || createdMs.doubleValue <= 0) return @"";
    NSTimeInterval created = createdMs.doubleValue / 1000.0;
    NSTimeInterval age = [[NSDate date] timeIntervalSince1970] - created;
    if (age < 60) return @"Just now";
    if (age < 3600) return [NSString stringWithFormat:@"%ldm ago", (long)(age / 60)];
    if (age < 86400) return [NSString stringWithFormat:@"%ldh ago", (long)(age / 3600)];
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:created];
    if ([cal isDateInYesterday:date]) return @"Yesterday";
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateStyle = NSDateFormatterMediumStyle;
    formatter.timeStyle = NSDateFormatterNoStyle;
    return [formatter stringFromDate:date];
}

// YES when the agent is busy in this session (time.busy past
// time.idle). The list endpoint carries the same time block the
// chat's idle check reads.
static BOOL OCSessionIsWorking(NSDictionary *session) {
    NSDictionary *time = session[@"time"];
    if (![time isKindOfClass:[NSDictionary class]]) return NO;
    NSNumber *busy = time[@"busy"];
    NSNumber *idle = time[@"idle"];
    if (![busy isKindOfClass:[NSNumber class]] || ![idle isKindOfClass:[NSNumber class]]) return NO;
    return busy.longLongValue > 0 && idle.longLongValue < busy.longLongValue;
}

@implementation OCSessionsViewController

// FreeMilk's greeting cover: a large greeting over the Threads
// list, the way FreeMilk greets you on its home tab. Time-based,
// in the rounded system font.
static NSString *OCGreetingForNow(void) {
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSInteger hour = [cal component:NSCalendarUnitHour fromDate:[NSDate date]];
    if (hour < 12) return @"Good morning";
    if (hour < 17) return @"Good afternoon";
    return @"Good evening";
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"Threads";
    self.view.backgroundColor = [OCTheme backgroundBase];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(newChat)];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Engine" style:UIBarButtonItemStylePlain target:self action:@selector(showEngine)];

    self.greetingLabel = [[UILabel alloc] init];
    self.greetingLabel.text = OCGreetingForNow();
    UIFont *base = [UIFont systemFontOfSize:28 weight:UIFontWeightBold];
    UIFontDescriptor *rounded = [[base fontDescriptor] fontDescriptorWithDesign:UIFontDescriptorSystemDesignRounded];
    self.greetingLabel.font = [UIFont fontWithDescriptor:rounded size:28] ?: base;
    self.greetingLabel.textColor = [OCTheme textStrong];
    self.greetingLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.greetingLabel];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.font = [UIFont systemFontOfSize:13];
    self.statusLabel.textColor = [OCTheme textBase];
    self.statusLabel.textAlignment = NSTextAlignmentLeft;
    self.statusLabel.numberOfLines = 0;
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.statusLabel];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = [OCTheme backgroundBase];
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableView];
    self.refreshControl = [[UIRefreshControl alloc] init];
    [self.refreshControl addTarget:self action:@selector(reloadSessions) forControlEvents:UIControlEventValueChanged];
    [self.tableView addSubview:self.refreshControl];

    UISearchController *search = [[UISearchController alloc] initWithSearchResultsController:nil];
    search.searchResultsUpdater = self;
    search.obscuresBackgroundDuringPresentation = NO;
    search.searchBar.placeholder = @"Search chats";
    self.navigationItem.searchController = search;

    [NSLayoutConstraint activateConstraints:@[
        [self.greetingLabel.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [self.greetingLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.greetingLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [self.statusLabel.topAnchor constraintEqualToAnchor:self.greetingLabel.bottomAnchor constant:4],
        [self.statusLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [self.tableView.topAnchor constraintEqualToAnchor:self.statusLabel.bottomAnchor constant:8],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    // The status line used to freeze at whatever the engine state
    // was when the list last loaded: an auto-start (or a stop from
    // Integrations) while Threads was open left it wrong until the
    // next pull to refresh. Watch the engine like the other tabs.
    __weak typeof(self) weakSelf = self;
    self.engineStateToken = [[OCEngine shared] addStateChangeObserver:^(OCEngineState state) {
        (void)state;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf updateStatusLine]; });
    }];

    // Cache first: render the persisted session list now, so
    // Threads paints instantly even while the guest server is
    // busy. viewWillAppear refreshes in the background and
    // updates in place; a failed refresh keeps these rows.
    self.pendingDeleteIDs = [NSMutableSet set];
    self.sessionsBackoff = 5.0;
    NSArray *cached = [OCServerClient cachedSessions];
    if (cached.count) {
        self.sessions = cached;
        [self groupSessionsIntoSections];
        [self.tableView reloadData];
        [self updateStatusLine];
    }
}

- (void)dealloc {
    [[OCEngine shared] removeStateChangeObserver:self.engineStateToken];
}

// Status line for the current engine state, without clobbering a
// load failure (which explains itself) or the empty-list hint.
- (void)updateStatusLine {
    if (self.statusOverride.length) {
        self.statusLabel.text = self.statusOverride;
        return;
    }
    if (self.listLoadFailed) return;
    if (!self.sessions.count) {
        self.statusLabel.text = @"No sessions yet. Tap + to start one.";
        return;
    }
    self.statusLabel.text = [NSString stringWithFormat:@"Engine: %@", [OCEngine shared].stateDescription];
}

- (NSArray *)sessionsExcludingPendingDeletes:(NSArray *)sessions {
    if (!self.pendingDeleteIDs.count) return sessions ?: @[];
    NSMutableArray *kept = [NSMutableArray array];
    for (id item in sessions) {
        if ([item isKindOfClass:[NSDictionary class]] && [self.pendingDeleteIDs containsObject:item[@"id"] ?: @""]) continue;
        [kept addObject:item];
    }
    return kept;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadSessions];
}

- (void)showEngine {
    // The button says Engine, so it opens the Engine screen, not
    // just the Integrations tab (which used to leave the user one
    // more tap away from the screen the button names).
    UITabBarController *tabs = self.tabBarController;
    if (tabs.viewControllers.count > 1) tabs.selectedIndex = 1;
    UINavigationController *nav = tabs.viewControllers[1];
    if ([nav isKindOfClass:[UINavigationController class]]) {
        OCEngineViewController *vc = [[OCEngineViewController alloc] init];
        [nav pushViewController:vc animated:YES];
    }
}

- (OCServerClient *)client {
    OCSettings *s = [OCSettings shared];
    return [[OCServerClient alloc] initWithServerURL:s.serverURL password:[s serverPassword]];
}

- (void)reloadSessions {
    // Background refresh over the cached list: one fetch at a
    // time (the client also coalesces duplicates), rows stay
    // visible while it runs, and a transient timeout keeps the
    // rows and retries with backoff instead of clearing the
    // list into "Could not load chats".
    if (self.sessionsFetchInFlight) return;
    self.sessionsFetchInFlight = YES;
    OCEngine *engine = [OCEngine shared];
    if (!self.statusOverride.length && self.sessions.count) {
        self.statusLabel.text = [NSString stringWithFormat:@"Engine: %@", engine.stateDescription];
    }
    __weak typeof(self) weakSelf = self;
    [[self client] listSessionsWithCompletion:^(NSArray *sessions, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.sessionsFetchInFlight = NO;
        [strongSelf.refreshControl endRefreshing];
        if (error) {
            if (strongSelf.sessions.count) {
                strongSelf.statusOverride = [NSString stringWithFormat:@"Engine: %@  ·  Could not refresh chats (%@). Retrying…", engine.stateDescription, error.localizedDescription ?: @"server not answering"];
                [strongSelf updateStatusLine];
                [strongSelf scheduleSessionsRetry];
            } else {
                strongSelf.listLoadFailed = YES;
                strongSelf.statusLabel.text = [NSString stringWithFormat:@"Engine: %@  ·  Could not load chats (%@). Pull to retry.", engine.stateDescription, error.localizedDescription ?: @"server not answering"];
            }
            return;
        }
        strongSelf.listLoadFailed = NO;
        strongSelf.sessionsBackoff = 5.0;
        if (![strongSelf.statusOverride hasPrefix:@"Deleting"] && ![strongSelf.statusOverride isEqualToString:@"Could not delete that chat. Try again."]) {
            strongSelf.statusOverride = nil;
        }
        strongSelf.sessions = [strongSelf sessionsExcludingPendingDeletes:sessions];
        [strongSelf groupSessionsIntoSections];
        [strongSelf.tableView reloadData];
        [strongSelf updateStatusLine];
        if (!strongSelf.sessions.count && !strongSelf.statusOverride.length) strongSelf.statusLabel.text = @"No sessions yet. Tap + to start one.";
    }];
}

- (void)scheduleSessionsRetry {
    if (self.sessionsRetryPending) return;
    self.sessionsRetryPending = YES;
    NSTimeInterval delay = self.sessionsBackoff;
    self.sessionsBackoff = MIN(30.0, self.sessionsBackoff * 2.0);
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.sessionsRetryPending = NO;
        if (!strongSelf.view.window) return;
        [strongSelf reloadSessions];
    });
}

// Group the list into Today / Earlier by time.created. Sessions
// without a time land in Earlier; if none has a time at all there
// is a single section with no header.
- (void)groupSessionsIntoSections {
    NSMutableArray *today = [NSMutableArray array];
    NSMutableArray *earlier = [NSMutableArray array];
    NSCalendar *cal = [NSCalendar currentCalendar];
    BOOL anyTime = NO;
    NSArray *visible = self.sessions;
    if (self.searchText.length) {
        // Search filters by title, the way the reference's session
        // search does; a filtered list is one flat section.
        NSPredicate *match = [NSPredicate predicateWithFormat:@"title CONTAINS[cd] %@", self.searchText];
        visible = [self.sessions filteredArrayUsingPredicate:match];
    }
    for (NSDictionary *s in visible) {
        NSDictionary *time = s[@"time"];
        NSNumber *created = [time isKindOfClass:[NSDictionary class]] ? time[@"created"] : nil;
        if ([created isKindOfClass:[NSNumber class]] && created.doubleValue > 0) {
            anyTime = YES;
            NSDate *date = [NSDate dateWithTimeIntervalSince1970:created.doubleValue / 1000.0];
            if ([cal isDateInToday:date]) [today addObject:s];
            else [earlier addObject:s];
        } else {
            [earlier addObject:s];
        }
    }
    if (self.searchText.length) {
        self.sectionTitles = @[];
        self.sectionedSessions = @[visible];
        return;
    }
    if (!anyTime) {
        self.sectionTitles = @[];
        self.sectionedSessions = @[self.sessions];
        return;
    }
    NSMutableArray *titles = [NSMutableArray array];
    NSMutableArray *sections = [NSMutableArray array];
    if (today.count) { [titles addObject:@"Today"]; [sections addObject:today]; }
    if (earlier.count) { [titles addObject:@"Earlier"]; [sections addObject:earlier]; }
    self.sectionTitles = titles;
    self.sectionedSessions = sections;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    self.searchText = searchController.searchBar.text;
    [self groupSessionsIntoSections];
    [self.tableView reloadData];
}

- (void)newChat {
    // + opens the chat at once on a local placeholder; the
    // chat creates the server session in the background and
    // queues a prompt sent before the session ID lands. The
    // old flow blocked on the whole create round trip, which
    // timed out while the server was busy.
    NSMutableDictionary *placeholder = [NSMutableDictionary dictionary];
    placeholder[@"id"] = @"";
    placeholder[@"title"] = @"New thread";
    placeholder[@"pendingCreate"] = @YES;
    OCSettings *settings = [OCSettings shared];
    if (settings.model.length) {
        placeholder[@"model"] = @{@"id": settings.model, @"providerID": settings.modelProviderID ?: @""};
    }
    [self openChatWithSession:placeholder];
}

- (void)openSession:(NSDictionary *)session {
    // Tapping a thread opens the chat on that OpenCode session.
    // No pairing, no connect screen, no QR, no sign-in: the chat
    // talks directly to the server on 4096.
    // The Terminal stays reachable from the Engine tab (Show
    // terminal).
    [self openChatWithSession:session];
}

- (void)openChatWithSession:(NSDictionary *)session {
    OCChatViewController *chat = [[OCChatViewController alloc] initWithSession:session];
    [self.navigationController pushViewController:chat animated:YES];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return MAX(1, (NSInteger)self.sectionedSessions.count);
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (section < (NSInteger)self.sectionTitles.count) return self.sectionTitles[section];
    return nil;
}

- (NSArray *)sessionsInSection:(NSInteger)section {
    if (section < (NSInteger)self.sectionedSessions.count) return self.sectionedSessions[section];
    return @[];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    return [self sessionsInSection:section].count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"SessionCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
    NSDictionary *s = [self sessionsInSection:indexPath.section][indexPath.row];
    NSString *title = s[@"title"];
    if (![title isKindOfClass:[NSString class]] || !title.length) title = @"New session";
    cell.textLabel.text = title;
    cell.textLabel.textColor = [OCTheme textStrong];
    cell.backgroundColor = [OCTheme backgroundBase];
    NSDictionary *model = s[@"model"];
    NSString *modelID = [model isKindOfClass:[NSDictionary class]] ? model[@"id"] : nil;
    NSNumber *cost = s[@"cost"];
    NSMutableString *detail = [NSMutableString string];
    NSDictionary *time = s[@"time"];
    NSString *when = OCRelativeTime([time isKindOfClass:[NSDictionary class]] ? time[@"created"] : nil);
    if (when.length) [detail appendString:when];
    if ([modelID isKindOfClass:[NSString class]]) {
        if (detail.length) [detail appendString:@"  ·  "];
        [detail appendString:modelID];
    }
    if ([cost isKindOfClass:[NSNumber class]] && cost.doubleValue > 0) [detail appendFormat:@"  ·  $%.4f", cost.doubleValue];
    if (OCSessionIsWorking(s)) {
        if (detail.length) [detail appendString:@"  ·  "];
        [detail appendString:@"Working"];
    }
    cell.detailTextLabel.text = detail;
    cell.detailTextLabel.textColor = [OCTheme textBase];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self openSession:[self sessionsInSection:indexPath.section][indexPath.row]];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath { (void)indexPath; return YES; }

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    NSDictionary *s = [self sessionsInSection:indexPath.section][indexPath.row];
    NSString *sessionID = s[@"id"];
    if (![sessionID isKindOfClass:[NSString class]] || !sessionID.length) return;
    if ([self.pendingDeleteIDs containsObject:sessionID]) return;
    // Optimistic delete: the row goes now; the server delete
    // runs in the background with retry/backoff. The old flow
    // waited on the round trip, timed out while the server
    // was busy, and left the row in place with a failure
    // message. The row only comes back if every attempt
    // fails.
    NSUInteger originalIndex = [self.sessions indexOfObject:s];
    [self.pendingDeleteIDs addObject:sessionID];
    NSMutableArray *kept = [self.sessions mutableCopy];
    [kept removeObject:s];
    self.sessions = kept;
    [OCServerClient cacheSessions:kept];
    [self groupSessionsIntoSections];
    [tableView reloadData];
    self.statusOverride = @"Deleting chat…";
    [self updateStatusLine];
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Threads: delete start session=%@", sessionID]];
    [self deleteSession:s originalIndex:originalIndex attempt:1];
}

- (void)deleteSession:(NSDictionary *)session originalIndex:(NSUInteger)originalIndex attempt:(NSUInteger)attempt {
    NSString *sessionID = session[@"id"];
    __weak typeof(self) weakSelf = self;
    [[self client] deleteSession:sessionID attempt:attempt statusCompletion:^(NSInteger status, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        // A 404 means an earlier timed-out attempt landed.
        if (!error || status == 404) {
            [strongSelf.pendingDeleteIDs removeObject:sessionID];
            [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Threads: delete done session=%@ attempt=%lu http=%ld", sessionID, (unsigned long)attempt, (long)status]];
            if ([strongSelf.statusOverride isEqualToString:@"Deleting chat…"]) strongSelf.statusOverride = nil;
            [strongSelf updateStatusLine];
            [strongSelf reloadSessions];
            return;
        }
        if (attempt < 4) {
            NSTimeInterval delay = attempt == 1 ? 2.0 : (attempt == 2 ? 5.0 : 10.0);
            [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Threads: delete retry session=%@ attempt=%lu http=%ld in %.0fs", sessionID, (unsigned long)attempt, (long)status, delay]];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) retrySelf = weakSelf;
                if (!retrySelf) return;
                if (![retrySelf.pendingDeleteIDs containsObject:sessionID]) return;
                [retrySelf deleteSession:session originalIndex:originalIndex attempt:attempt + 1];
            });
            return;
        }
        // Retries exhausted: put the row back where it was.
        [strongSelf.pendingDeleteIDs removeObject:sessionID];
        NSMutableArray *restored = [strongSelf.sessions mutableCopy];
        NSUInteger insertAt = originalIndex == NSNotFound ? restored.count : MIN(originalIndex, restored.count);
        [restored insertObject:session atIndex:insertAt];
        strongSelf.sessions = restored;
        [OCServerClient cacheSessions:restored];
        [strongSelf groupSessionsIntoSections];
        [strongSelf.tableView reloadData];
        strongSelf.statusOverride = @"Could not delete that chat. Try again.";
        [strongSelf updateStatusLine];
        [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Threads: delete failed session=%@ attempts=%lu http=%ld", sessionID, (unsigned long)attempt, (long)status]];
    }];
}

@end
