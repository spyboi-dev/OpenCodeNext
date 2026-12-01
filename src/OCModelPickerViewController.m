// OCModelPickerViewController - pick the model, models only (see the header).
#import "OCModelPickerViewController.h"
#import "OCServerClient.h"
#import "OCSettings.h"

static const CGFloat OCModelPickerRowHeight = 56;

@interface OCModelPickerViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *sessionID;
@property (nonatomic, copy, nullable) NSString *currentModelID;
@property (nonatomic, copy, nullable) NSString *currentProviderID;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *providerIDs; // ordered provider IDs
@property (nonatomic, strong) NSDictionary *modelsByProvider; // providerID -> model dicts
@property (nonatomic, assign) BOOL loadFailed;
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
        // A sane card height before the models load; reload
        // replaces it with the real one.
        self.preferredContentSize = CGSizeMake(0, 320);
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    // Transparent: the glass card behind shows through.
    self.view.backgroundColor = [UIColor clearColor];
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = [UIColor clearColor];
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = OCModelPickerRowHeight;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableView];
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:8],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-8],
    ]];
    [self reload];
}

- (OCServerClient *)client {
    OCSettings *s = [OCSettings shared];
    return [[OCServerClient alloc] initWithServerURL:s.serverURL password:[s serverPassword]];
}

- (void)updatePreferredContentSize {
    NSInteger rows = 0;
    for (NSString *providerID in self.providerIDs) rows += [(NSArray *)self.modelsByProvider[providerID] count];
    if (!self.providerIDs.count) rows = 1;
    CGFloat height = rows * OCModelPickerRowHeight + self.providerIDs.count * 30 + 16;
    self.preferredContentSize = CGSizeMake(0, height);
}

- (void)reload {
    __weak typeof(self) weakSelf = self;
    OCServerClient *client = [self client];
    [client listModelsWithCompletion:^(NSArray *models, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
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
    }];
}

#pragma mark - Table

// One section per provider, in server order. A failed load with no
// models shows a single "Could not load models." row instead.
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    if (!self.providerIDs.count && self.loadFailed) return 1;
    return self.providerIDs.count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    (void)tableView;
    return 30;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    (void)tableView;
    NSString *title = @"Models";
    if (self.providerIDs.count) {
        NSString *providerID = self.providerIDs[section];
        title = providerID.length ? providerID : @"Models";
    }
    UILabel *label = [[UILabel alloc] init];
    label.text = [title uppercaseString];
    label.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    label.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.55];
    UIView *wrap = [[UIView alloc] init];
    wrap.backgroundColor = [UIColor clearColor];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [label.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [label.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor],
    ]];
    return wrap;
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
        label.text = @"Could not load models.";
        label.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
        label.textColor = [[UIColor whiteColor] colorWithAlphaComponent:0.6];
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

    // Gray circular icon with the model's initial.
    UIView *iconCircle = [[UIView alloc] init];
    iconCircle.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.14];
    iconCircle.layer.cornerRadius = 20;
    iconCircle.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:iconCircle];
    UILabel *initial = [[UILabel alloc] init];
    initial.text = [[name substringToIndex:1] uppercaseString];
    initial.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    initial.textColor = [UIColor whiteColor];
    initial.textAlignment = NSTextAlignmentCenter;
    initial.translatesAutoresizingMaskIntoConstraints = NO;
    [iconCircle addSubview:initial];

    UILabel *label = [[UILabel alloc] init];
    label.text = name;
    label.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    label.textColor = [UIColor whiteColor];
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
        [iconCircle.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:20],
        [iconCircle.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [iconCircle.widthAnchor constraintEqualToConstant:40],
        [iconCircle.heightAnchor constraintEqualToConstant:40],
        [initial.centerXAnchor constraintEqualToAnchor:iconCircle.centerXAnchor],
        [initial.centerYAnchor constraintEqualToAnchor:iconCircle.centerYAnchor],
        [label.leadingAnchor constraintEqualToAnchor:iconCircle.trailingAnchor constant:14],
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
    if (![modelID isKindOfClass:[NSString class]] || ![providerID isKindOfClass:[NSString class]]) return;
    [[self client] setModel:modelID providerID:providerID forSession:self.sessionID completion:^(NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || error) return;
        strongSelf.currentModelID = modelID;
        strongSelf.currentProviderID = providerID;
        [strongSelf.tableView reloadData];
        if (strongSelf.selectionChanged) strongSelf.selectionChanged(modelID, providerID);
    }];
    // Tapping a row selects the model and dismisses the card at once;
    // the switch above still lands through selectionChanged.
    if (self.dismissHandler) self.dismissHandler();
}

@end
