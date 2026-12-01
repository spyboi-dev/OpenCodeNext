// OCModelPickerViewController - pick the model, models only (see the header).
#import "OCModelPickerViewController.h"
#import "OCServerClient.h"
#import "OCSettings.h"
#import "OCTheme.h"

static const CGFloat OCModelPickerRowHeight = 48;

@interface OCModelPickerViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *sessionID;
@property (nonatomic, copy, nullable) NSString *currentModelID;
@property (nonatomic, copy, nullable) NSString *currentProviderID;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *providerIDs; // ordered provider IDs
@property (nonatomic, strong) NSDictionary *modelsByProvider; // providerID -> model dicts
@property (nonatomic, assign) BOOL loadFailed;
@property (nonatomic, assign) BOOL loading;
@end

@implementation OCModelPickerViewController

- (instancetype)initWithSessionID:(NSString *)sessionID
                  currentModelID:(NSString *)modelID
                currentProviderID:(NSString *)providerID {
    if ((self = [super init])) {
        _sessionID = [sessionID copy];
        _currentModelID = [modelID copy];
        _currentProviderID = [providerID copy];
        _providerIDs = @[];
        _modelsByProvider = @{};
        _loading = YES;
        // The loading card's height before the models arrive;
        // reload replaces it with the real one.
        self.preferredContentSize = CGSizeMake(0, 120);
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Hosted in the glass card: transparent, the card's Liquid
    // Glass behind shows through. No title bar or Done button —
    // tapping a row selects and dismisses, tapping outside the
    // card dismisses too.
    self.view.backgroundColor = [UIColor clearColor];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = [UIColor clearColor];
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    // No scroll line on the card; the list still scrolls.
    self.tableView.showsVerticalScrollIndicator = NO;
    self.tableView.showsHorizontalScrollIndicator = NO;
    self.tableView.rowHeight = OCModelPickerRowHeight;
    // The card insets the table itself; no extra safe-area inset
    // on top of that.
    self.tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableView];
    // A 12 pt inset top and bottom keeps the first and last
    // rows clear of the card's rounded corners.
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:12],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-12],
    ]];
    [self reload];
}

// The card sizes from this: one 48 pt row per model plus the
// table's 12+12 inset. With no models yet (loading, failed, or
// empty) it is a single status row, with a 120 pt floor so the
// card does not collapse.
- (void)updatePreferredContentSize {
    NSInteger rows = 0;
    for (NSString *providerID in self.providerIDs) rows += [(NSArray *)self.modelsByProvider[providerID] count];
    CGFloat height = rows * OCModelPickerRowHeight + 24;
    if (!self.providerIDs.count) height = 120;
    self.preferredContentSize = CGSizeMake(0, height);
}

- (OCServerClient *)client {
    OCSettings *s = [OCSettings shared];
    return [[OCServerClient alloc] initWithServerURL:s.serverURL password:[s serverPassword]];
}

- (void)reload {
    __weak typeof(self) weakSelf = self;
    OCServerClient *client = [self client];
    [client listModelsWithCompletion:^(NSArray *models, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.loading = NO;
        if (error) { strongSelf.loadFailed = YES; }
        else {
            strongSelf.loadFailed = NO;
            NSMutableDictionary *byProvider = [NSMutableDictionary dictionary];
            NSMutableArray *order = [NSMutableArray array];
            for (NSDictionary *model in models ?: @[]) {
                NSString *providerID = model[@"providerID"];
                if (![providerID isKindOfClass:[NSString class]]) providerID = @"";
                if (!byProvider[providerID]) {
                    byProvider[providerID] = [NSMutableArray array];
                    [order addObject:providerID];
                }
                [byProvider[providerID] addObject:model];
            }
            strongSelf.modelsByProvider = byProvider;
            strongSelf.providerIDs = order;
        }
        [strongSelf updatePreferredContentSize];
        [strongSelf.tableView reloadData];
        // Start at the very top: the card just grew to fit, and
        // a kept scroll offset would leave the first model row
        // half cut under the card's top corner.
        [strongSelf.tableView setContentOffset:CGPointZero animated:NO];
    }];
}

#pragma mark - Table

// Models are grouped by provider internally, in server order,
// but the card shows no provider heading — just the model rows.
// With no models yet the picker shows one status row instead of
// a blank body: "Loading models…" while the request runs,
// "Could not load models." after a failure, "No models
// available." after a successful but empty answer.
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return self.providerIDs.count ? self.providerIDs.count : 1;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return 0;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (!self.providerIDs.count) return 1;
    return [(NSArray *)self.modelsByProvider[self.providerIDs[section]] count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"PickerCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellID];
        cell.backgroundColor = [UIColor clearColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    for (UIView *v in cell.contentView.subviews) [v removeFromSuperview];

    if (!self.providerIDs.count) {
        UILabel *label = [[UILabel alloc] init];
        label.text = self.loading ? @"Loading models…"
            : (self.loadFailed ? @"Could not load models." : @"No models available.");
        label.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
        label.textColor = [OCTheme textWeak];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:20],
            [label.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-20],
        ]];
        return cell;
    }
    NSArray *models = self.modelsByProvider[self.providerIDs[indexPath.section]];
    NSDictionary *model = models[indexPath.row];
    NSString *modelID = model[@"id"] ?: model[@"modelID"];
    NSString *providerID = model[@"providerID"];
    NSString *name = model[@"name"];
    if (![name isKindOfClass:[NSString class]] || !name.length) name = modelID;
    if (![name isKindOfClass:[NSString class]]) name = @"?";

    // The row is the model name only — no avatar circle, like the
    // real OpenCode app. A blue checkmark marks the selected model.
    UILabel *label = [[UILabel alloc] init];
    label.text = name;
    label.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    label.textColor = [OCTheme textStrong];
    label.numberOfLines = 1;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:label];

    BOOL current = [modelID isKindOfClass:[NSString class]] && [modelID isEqualToString:self.currentModelID ?: @""]
        && [providerID isKindOfClass:[NSString class]] && [providerID isEqualToString:self.currentProviderID ?: @""];
    UIImageView *check = nil;
    if (current) {
        check = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"checkmark"]];
        check.tintColor = [UIColor systemBlueColor];
        check.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:check];
    }

    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:20],
        [label.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
    ]];
    if (check) {
        [constraints addObjectsFromArray:@[
            [label.trailingAnchor constraintLessThanOrEqualToAnchor:check.leadingAnchor constant:-12],
            [check.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-20],
            [check.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
            [check.widthAnchor constraintEqualToConstant:20],
            [check.heightAnchor constraintEqualToConstant:20],
        ]];
    } else {
        [constraints addObject:[label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-20]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (!self.providerIDs.count) return;
    __weak typeof(self) weakSelf = self;
    NSArray *models = self.modelsByProvider[self.providerIDs[indexPath.section]];
    NSDictionary *model = models[indexPath.row];
    NSString *modelID = model[@"id"] ?: model[@"modelID"];
    NSString *providerID = model[@"providerID"];
    NSString *name = model[@"name"];
    if (![modelID isKindOfClass:[NSString class]] || ![providerID isKindOfClass:[NSString class]]) return;
    [[self client] setModel:modelID providerID:providerID forSession:self.sessionID completion:^(NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || error) return;
        strongSelf.currentModelID = modelID;
        strongSelf.currentProviderID = providerID;
        [strongSelf.tableView reloadData];
        if (strongSelf.selectionChanged) strongSelf.selectionChanged(modelID, providerID, [name isKindOfClass:[NSString class]] && name.length ? name : nil);
    }];
    // Tapping a row selects the model and dismisses the card at
    // once; the switch above still lands through selectionChanged.
    if (self.dismissHandler) self.dismissHandler();
}

@end
