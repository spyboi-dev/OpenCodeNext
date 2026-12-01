// OCChangesViewController - review what the session changed (see the header).
#import "OCChangesViewController.h"
#import "OCServerClient.h"
#import "OCSettings.h"
#import "OCTheme.h"

@interface OCChangesViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *sessionID;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *files; // diff dicts
@property (nonatomic, strong) NSMutableSet *expandedPaths;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, assign) BOOL loadFailed;
@property (nonatomic, assign) BOOL reverted;
@end

@implementation OCChangesViewController

- (instancetype)initWithSessionID:(NSString *)sessionID {
    if ((self = [super init])) {
        _sessionID = [sessionID copy];
        _files = @[];
        _expandedPaths = [NSMutableSet set];
        self.title = @"Review changes";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [OCTheme backgroundBase];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"Revert" style:UIBarButtonItemStylePlain target:self action:@selector(revertTapped)];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleGrouped];
    self.tableView.backgroundColor = [OCTheme backgroundBase];
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableView];
    UIRefreshControl *refresh = [[UIRefreshControl alloc] init];
    [refresh addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];
    self.tableView.refreshControl = refresh;

    self.emptyLabel = [[UILabel alloc] init];
    self.emptyLabel.font = [UIFont systemFontOfSize:15];
    self.emptyLabel.textColor = [OCTheme textWeak];
    self.emptyLabel.textAlignment = NSTextAlignmentCenter;
    self.emptyLabel.numberOfLines = 0;
    self.emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.emptyLabel];

    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.emptyLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [self.emptyLabel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
        [self.emptyLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:32],
        [self.emptyLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-32],
    ]];
    [self reload];
}

- (OCServerClient *)client {
    OCSettings *s = [OCSettings shared];
    return [[OCServerClient alloc] initWithServerURL:s.serverURL password:[s serverPassword]];
}

- (void)reload {
    __weak typeof(self) weakSelf = self;
    [[self client] fetchDiffForSession:self.sessionID completion:^(NSArray *diff, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.tableView.refreshControl endRefreshing];
        if (error) {
            strongSelf.loadFailed = YES;
            strongSelf.files = @[];
            strongSelf.emptyLabel.text = @"Could not load changes. Pull to retry.";
            strongSelf.emptyLabel.hidden = NO;
        } else {
            strongSelf.loadFailed = NO;
            strongSelf.files = diff ?: @[];
            strongSelf.emptyLabel.hidden = strongSelf.files.count > 0;
            if (!strongSelf.files.count) strongSelf.emptyLabel.text = @"No changes yet. Files the agent edits show up here.";
        }
        [strongSelf.tableView reloadData];
    }];
}

- (void)revertTapped {
    NSString *title = self.reverted ? @"Unrevert changes?" : @"Revert changes?";
    NSString *message = self.reverted
        ? @"This restores the changes that were reverted."
        : @"This undoes everything this session changed. The files go back to how they were before it started.";
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:self.reverted ? @"Unrevert" : @"Revert" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        void (^done)(NSError *) = ^(NSError *error) {
            if (error) return;
            strongSelf.reverted = !strongSelf.reverted;
            strongSelf.navigationItem.rightBarButtonItem.title = strongSelf.reverted ? @"Unrevert" : @"Revert";
            [strongSelf reload];
        };
        if (strongSelf.reverted) [[strongSelf client] unrevertSession:strongSelf.sessionID completion:done];
        else [[strongSelf client] revertSession:strongSelf.sessionID completion:done];
    }]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:confirm animated:YES completion:nil];
}

+ (NSString *)diffStatForFile:(NSDictionary *)file {
    NSNumber *add = file[@"additions"];
    NSNumber *del = file[@"deletions"];
    NSMutableArray *parts = [NSMutableArray array];
    if ([add isKindOfClass:[NSNumber class]] && add.integerValue > 0) [parts addObject:[NSString stringWithFormat:@"+%ld", (long)add.integerValue]];
    if ([del isKindOfClass:[NSNumber class]] && del.integerValue > 0) [parts addObject:[NSString stringWithFormat:@"\u2212%ld", (long)del.integerValue]];
    return [parts componentsJoinedByString:@"  "];
}

// A unified diff as one attributed string: added lines green,
// removed lines red, hunk headers grey, the rest plain. Capped
// at 4000 characters per file so a huge patch cannot grow a cell
// without bound.
+ (NSAttributedString *)attributedDiffForPatch:(NSString *)patch {
    NSString *shown = patch.length > 4000 ? [[patch substringToIndex:4000] stringByAppendingString:@"\n…"] : patch;
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] init];
    UIFont *mono = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    for (NSString *line in [shown componentsSeparatedByString:@"\n"]) {
        UIColor *color = [OCTheme textStrong];
        if ([line hasPrefix:@"+"] && ![line hasPrefix:@"+++"]) color = [OCTheme diffAdd];
        else if ([line hasPrefix:@"-"] && ![line hasPrefix:@"---"]) color = [OCTheme diffDelete];
        else if ([line hasPrefix:@"@@"]) color = [OCTheme textWeak];
        NSAttributedString *piece = [[NSAttributedString alloc] initWithString:[line stringByAppendingString:@"\n"]
                                                                     attributes:@{NSFontAttributeName: mono, NSForegroundColorAttributeName: color}];
        [attr appendAttributedString:piece];
    }
    return attr;
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return self.files.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    NSDictionary *file = self.files[section];
    NSString *path = file[@"file"];
    BOOL expanded = [path isKindOfClass:[NSString class]] && [self.expandedPaths containsObject:path];
    return expanded ? 2 : 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *file = self.files[indexPath.section];
    if (indexPath.row == 1) {
        static NSString *diffID = @"DiffCell";
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:diffID];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:diffID];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            cell.backgroundColor = [UIColor clearColor];
        }
        for (UIView *v in cell.contentView.subviews) [v removeFromSuperview];
        NSString *patch = file[@"patch"];
        if (![patch isKindOfClass:[NSString class]]) patch = @"";
        UILabel *label = [[UILabel alloc] init];
        label.attributedText = [OCChangesViewController attributedDiffForPatch:patch];
        label.numberOfLines = 0;
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [label.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
        ]];
        return cell;
    }
    static NSString *cellID = @"FileCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellID];
        cell.backgroundColor = [UIColor clearColor];
    }
    NSString *path = file[@"file"];
    if (![path isKindOfClass:[NSString class]]) path = @"?";
    cell.textLabel.text = [path lastPathComponent];
    cell.textLabel.font = [UIFont systemFontOfSize:16];
    cell.textLabel.textColor = [OCTheme textStrong];
    cell.detailTextLabel.text = [OCChangesViewController diffStatForFile:file];
    cell.detailTextLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightMedium];
    cell.detailTextLabel.textColor = [OCTheme textBase];
    NSString *status = file[@"status"];
    if ([status isKindOfClass:[NSString class]] && status.length && ![status isEqualToString:@"modified"]) {
        cell.textLabel.text = [[path lastPathComponent] stringByAppendingFormat:@"  (%@)", status];
    }
    BOOL expanded = [self.expandedPaths containsObject:path];
    cell.accessoryType = expanded ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row != 0) return;
    NSDictionary *file = self.files[indexPath.section];
    NSString *path = file[@"file"];
    if (![path isKindOfClass:[NSString class]]) return;
    if ([self.expandedPaths containsObject:path]) [self.expandedPaths removeObject:path];
    else [self.expandedPaths addObject:path];
    [tableView reloadSections:[NSIndexSet indexSetWithIndex:indexPath.section] withRowAnimation:UITableViewRowAnimationAutomatic];
}

@end
