// OCModelPickerViewController - pick the model, models only (see the header).
#import "OCModelPickerViewController.h"
#import "OCServerClient.h"
#import "OCSettings.h"
#import "OCTheme.h"

static const CGFloat OCModelPickerRowHeight = 44;
// Width is measured from the longest model name; this fraction
// is only the cap, so a very long name truncates instead of
// stretching the card to the screen edges.
static const CGFloat OCModelPickerMaxWidthFraction = 0.78;
static const CGFloat OCModelPickerMinimumWidth = 220;

@interface OCModelPickerViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *sessionID;
@property (nonatomic, copy, nullable) NSString *currentModelID;
@property (nonatomic, copy, nullable) NSString *currentProviderID;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *providerIDs; // ordered provider IDs
@property (nonatomic, strong) NSDictionary *modelsByProvider; // providerID -> model dicts
@property (nonatomic, assign) BOOL loadFailed;
@property (nonatomic, assign) BOOL loading;
@property (nonatomic, assign) BOOL reloadInFlight;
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
        // Cache first: group the persisted model list now, so
        // the card opens with real rows and the real measured
        // size. The background refresh in viewDidLoad updates
        // in place. "Loading models…" only shows with no cache.
        NSArray *cached = [OCServerClient cachedModels];
        if (cached.count) {
            [self applyModels:cached];
            _loading = NO;
            self.preferredContentSize = [self preferredSizeForScreenWidth:[UIScreen mainScreen].bounds.size.width];
        } else {
            // The loading card hugs its one status row; reload
            // replaces it with the real, measured size.
            self.preferredContentSize = CGSizeMake(OCModelPickerMinimumWidth, OCModelPickerRowHeight + 24);
        }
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

+ (UIFont *)nameFont {
    return [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
}

// The card sizes flexibly from this, recomputed whenever the
// model list changes: height is one compact row per model plus
// the table's 12+12 inset (the card caps it at 60% of the
// screen and the table scrolls past the cap), and width is the
// longest model name measured with the row font, plus the
// leading inset, the checkmark slot, and the trailing inset,
// capped at 78% of the screen width so a very long name
// truncates instead of stretching the card. With no models yet
// (loading, failed, or empty) it hugs the single status row.
- (CGSize)preferredSizeForScreenWidth:(CGFloat)screenWidth {
    NSInteger rows = 0;
    CGFloat longest = 0;
    NSDictionary *attrs = @{NSFontAttributeName: [OCModelPickerViewController nameFont]};
    for (NSString *providerID in self.providerIDs) {
        for (NSDictionary *model in self.modelsByProvider[providerID]) {
            rows++;
            NSString *name = model[@"name"];
            if (![name isKindOfClass:[NSString class]] || !name.length) name = model[@"id"] ?: model[@"modelID"];
            if (![name isKindOfClass:[NSString class]]) continue;
            CGFloat w = ceil([name sizeWithAttributes:attrs].width);
            if (w > longest) longest = w;
        }
    }
    CGFloat maxWidth = floor(screenWidth * OCModelPickerMaxWidthFraction);
    CGFloat width = 20 + longest + 12 + 20 + 20;
    if (width < OCModelPickerMinimumWidth) width = OCModelPickerMinimumWidth;
    if (width > maxWidth) width = maxWidth;
    CGFloat height = (rows ? rows : 1) * OCModelPickerRowHeight + 24;
    return CGSizeMake(width, height);
}

- (void)updatePreferredContentSize {
    CGFloat screenWidth = self.view.window ? self.view.window.bounds.size.width : [UIScreen mainScreen].bounds.size.width;
    self.preferredContentSize = [self preferredSizeForScreenWidth:screenWidth];
}

- (void)applyModels:(NSArray *)models {
    NSMutableDictionary *byProvider = [NSMutableDictionary dictionary];
    NSMutableArray *order = [NSMutableArray array];
    for (NSDictionary *model in models ?: @[]) {
        if (![model isKindOfClass:[NSDictionary class]]) continue;
        NSString *providerID = model[@"providerID"];
        if (![providerID isKindOfClass:[NSString class]]) providerID = @"";
        if (!byProvider[providerID]) {
            byProvider[providerID] = [NSMutableArray array];
            [order addObject:providerID];
        }
        [byProvider[providerID] addObject:model];
    }
    self.modelsByProvider = byProvider;
    self.providerIDs = order;
}

- (OCServerClient *)client {
    OCSettings *s = [OCSettings shared];
    return [[OCServerClient alloc] initWithServerURL:s.serverURL password:[s serverPassword]];
}

- (void)reload {
    // Background refresh over the cached rows: one fetch at a
    // time, cached rows stay on screen while it runs, and a
    // failed refresh keeps them. Only a cache-less failure
    // shows "Could not load models.".
    if (self.reloadInFlight) return;
    self.reloadInFlight = YES;
    BOOL hadModels = self.providerIDs.count > 0;
    __weak typeof(self) weakSelf = self;
    OCServerClient *client = [self client];
    [client listModelsWithCompletion:^(NSArray *models, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.reloadInFlight = NO;
        strongSelf.loading = NO;
        if (error) {
            if (!hadModels) strongSelf.loadFailed = YES;
        } else {
            strongSelf.loadFailed = NO;
            [strongSelf applyModels:models];
        }
        [strongSelf updatePreferredContentSize];
        [strongSelf.tableView reloadData];
        if (!hadModels) {
            // Start at the very top: the card just grew to fit,
            // and a kept scroll offset would leave the first
            // model row half cut under the card's top corner.
            [strongSelf.tableView setContentOffset:CGPointZero animated:NO];
        }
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
        label.font = [OCModelPickerViewController nameFont];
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
    label.font = [OCModelPickerViewController nameFont];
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
    if (!self.sessionID.length) {
        // New chat still creating its session: report the pick
        // locally; the chat applies it on the server as soon
        // as the session ID lands.
        self.currentModelID = modelID;
        self.currentProviderID = providerID;
        if (self.selectionChanged) self.selectionChanged(modelID, providerID, [name isKindOfClass:[NSString class]] && name.length ? name : nil);
        if (self.dismissHandler) self.dismissHandler();
        return;
    }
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
