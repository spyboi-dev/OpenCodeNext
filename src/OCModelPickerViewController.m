// OCModelPickerViewController - pick the model and the agent (see the header).
#import "OCModelPickerViewController.h"
#import "OCServerClient.h"
#import "OCSettings.h"
#import "OCTheme.h"

@interface OCModelPickerViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *sessionID;
@property (nonatomic, copy, nullable) NSString *currentModelID;
@property (nonatomic, copy, nullable) NSString *currentProviderID;
@property (nonatomic, copy, nullable) NSString *currentAgent;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *agents; // agent dicts
@property (nonatomic, strong) NSArray *providerIDs; // ordered provider IDs
@property (nonatomic, strong) NSDictionary *modelsByProvider; // providerID -> model dicts
@property (nonatomic, assign) BOOL loadFailed;
@end

@implementation OCModelPickerViewController

- (instancetype)initWithSessionID:(NSString *)sessionID
                  currentModelID:(NSString *)modelID
                currentProviderID:(NSString *)providerID
                    currentAgent:(NSString *)agent {
    if ((self = [super init])) {
        _sessionID = [sessionID copy];
        _currentModelID = [modelID copy];
        _currentProviderID = [providerID copy];
        _currentAgent = [agent copy];
        _agents = @[];
        _providerIDs = @[];
        _modelsByProvider = @{};
        self.title = @"Model";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [OCTheme backgroundBase];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(doneTapped)];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.backgroundColor = [OCTheme backgroundBase];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableView];
    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];
    [self reload];
}

- (void)doneTapped { [self dismissViewControllerAnimated:YES completion:nil]; }

- (OCServerClient *)client {
    OCSettings *s = [OCSettings shared];
    return [[OCServerClient alloc] initWithServerURL:s.serverURL password:[s serverPassword]];
}

- (void)reload {
    __weak typeof(self) weakSelf = self;
    OCServerClient *client = [self client];
    [client listAgentsWithCompletion:^(NSArray *agents, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!error) strongSelf.agents = agents ?: @[];
        [client listModelsWithCompletion:^(NSArray *models, NSError *error2) {
            if (!strongSelf) return;
            if (error2) { strongSelf.loadFailed = YES; }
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
            [strongSelf.tableView reloadData];
        }];
    }];
}

#pragma mark - Table

// Section 0 is Agents; the rest are providers, in server order.
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return 1 + self.providerIDs.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return @"Agent";
    NSString *providerID = self.providerIDs[section - 1];
    return providerID.length ? providerID : @"Models";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    if (section == 0) return MAX(1, (NSInteger)self.agents.count);
    return [(NSArray *)self.modelsByProvider[self.providerIDs[section - 1]] count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"PickerCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
        cell.backgroundColor = [OCTheme surfaceRaised];
    }
    if (indexPath.section == 0) {
        if (!self.agents.count) {
            cell.textLabel.text = self.loadFailed ? @"Could not load agents." : @"No agents on this server.";
            cell.textLabel.textColor = [OCTheme textWeak];
            cell.detailTextLabel.text = nil;
            cell.accessoryType = UITableViewCellAccessoryNone;
            return cell;
        }
        NSDictionary *agent = self.agents[indexPath.row];
        NSString *name = agent[@"name"];
        if (![name isKindOfClass:[NSString class]]) name = @"?";
        cell.textLabel.text = name;
        cell.textLabel.textColor = [OCTheme textStrong];
        NSString *desc = agent[@"description"];
        cell.detailTextLabel.text = [desc isKindOfClass:[NSString class]] ? desc : nil;
        cell.detailTextLabel.textColor = [OCTheme textBase];
        cell.accessoryType = [name isEqualToString:self.currentAgent ?: @""] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        return cell;
    }
    NSArray *models = self.modelsByProvider[self.providerIDs[indexPath.section - 1]];
    NSDictionary *model = models[indexPath.row];
    NSString *modelID = model[@"id"] ?: model[@"modelID"];
    NSString *providerID = model[@"providerID"];
    NSString *name = model[@"name"];
    if (![name isKindOfClass:[NSString class]] || !name.length) name = modelID;
    cell.textLabel.text = [name isKindOfClass:[NSString class]] ? name : @"?";
    cell.textLabel.textColor = [OCTheme textStrong];
    cell.detailTextLabel.text = nil;
    BOOL current = [modelID isKindOfClass:[NSString class]] && [modelID isEqualToString:self.currentModelID ?: @""]
        && [providerID isKindOfClass:[NSString class]] && [providerID isEqualToString:self.currentProviderID ?: @""];
    cell.accessoryType = current ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    __weak typeof(self) weakSelf = self;
    if (indexPath.section == 0) {
        if (!self.agents.count) return;
        NSDictionary *agent = self.agents[indexPath.row];
        NSString *name = agent[@"name"];
        if (![name isKindOfClass:[NSString class]]) return;
        [[self client] setAgent:name forSession:self.sessionID completion:^(NSError *error) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || error) return;
            strongSelf.currentAgent = name;
            [strongSelf.tableView reloadData];
            if (strongSelf.selectionChanged) strongSelf.selectionChanged(strongSelf.currentModelID, strongSelf.currentProviderID, name);
        }];
        return;
    }
    NSArray *models = self.modelsByProvider[self.providerIDs[indexPath.section - 1]];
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
        if (strongSelf.selectionChanged) strongSelf.selectionChanged(modelID, providerID, strongSelf.currentAgent);
    }];
}

@end
