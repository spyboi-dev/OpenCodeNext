// OCTodosViewController - the session's todo list (see the header).
#import "OCTodosViewController.h"
#import "OCServerClient.h"
#import "OCSettings.h"
#import "OCTheme.h"

@interface OCTodosViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, copy) NSString *sessionID;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray *todos;
@property (nonatomic, strong) UILabel *progressLabel;
@property (nonatomic, strong) UILabel *emptyLabel;
@property (nonatomic, assign) BOOL loadFailed;
@end

@implementation OCTodosViewController

- (instancetype)initWithSessionID:(NSString *)sessionID {
    if ((self = [super init])) {
        _sessionID = [sessionID copy];
        _todos = @[];
        self.title = @"Todos";
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [OCTheme backgroundBase];

    self.progressLabel = [[UILabel alloc] init];
    self.progressLabel.font = [UIFont systemFontOfSize:15];
    self.progressLabel.textColor = [OCTheme textBase];
    self.progressLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.progressLabel];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = [OCTheme backgroundBase];
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 56;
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
        [self.progressLabel.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:12],
        [self.progressLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.progressLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [self.tableView.topAnchor constraintEqualToAnchor:self.progressLabel.bottomAnchor constant:8],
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
    [[self client] fetchTodosForSession:self.sessionID completion:^(NSArray *todos, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.tableView.refreshControl endRefreshing];
        if (error) {
            strongSelf.loadFailed = YES;
            strongSelf.todos = @[];
        } else {
            strongSelf.loadFailed = NO;
            strongSelf.todos = todos ?: @[];
        }
        [strongSelf updateProgress];
        [strongSelf.tableView reloadData];
    }];
}

- (void)updateProgress {
    if (self.loadFailed) {
        self.emptyLabel.text = @"Could not load todos. Pull to retry.";
        self.emptyLabel.hidden = NO;
        self.progressLabel.text = @"";
        return;
    }
    if (!self.todos.count) {
        self.emptyLabel.text = @"No todos yet. The agent lists its plan here when it starts one.";
        self.emptyLabel.hidden = NO;
        self.progressLabel.text = @"";
        return;
    }
    self.emptyLabel.hidden = YES;
    NSInteger done = 0;
    for (NSDictionary *todo in self.todos) {
        if ([todo[@"status"] isEqualToString:@"completed"]) done++;
    }
    NSString *text = [NSString stringWithFormat:@"%ld of %ld completed", (long)done, (long)self.todos.count];
    NSMutableAttributedString *attr = [[NSMutableAttributedString alloc] initWithString:text];
    NSRange doneRange = [text rangeOfString:[NSString stringWithFormat:@"%ld", (long)done]];
    NSRange totalRange = [text rangeOfString:[NSString stringWithFormat:@"%ld completed", (long)self.todos.count]];
    if (doneRange.location != NSNotFound) [attr addAttribute:NSFontAttributeName value:[UIFont systemFontOfSize:15 weight:UIFontWeightBold] range:doneRange];
    if (totalRange.location != NSNotFound) [attr addAttribute:NSFontAttributeName value:[UIFont systemFontOfSize:15 weight:UIFontWeightBold] range:NSMakeRange(totalRange.location, [[NSString stringWithFormat:@"%ld", (long)self.todos.count] length])];
    self.progressLabel.attributedText = attr;
}

#pragma mark - Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView; (void)section;
    return self.todos.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"TodoCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:cellID];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = [UIColor clearColor];
    }
    NSDictionary *todo = self.todos[indexPath.row];
    NSString *content = todo[@"content"];
    if (![content isKindOfClass:[NSString class]]) content = @"";
    NSString *status = todo[@"status"];
    if (![status isKindOfClass:[NSString class]]) status = @"pending";
    NSString *priority = todo[@"priority"];
    BOOL completed = [status isEqualToString:@"completed"];
    BOOL cancelled = [status isEqualToString:@"cancelled"];
    BOOL active = [status isEqualToString:@"in_progress"];

    if (active) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    } else {
        NSString *mark = completed ? @"checkmark.circle.fill" : (cancelled ? @"xmark.circle.fill" : @"circle");
        UIImageView *markView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:mark]];
        markView.tintColor = completed ? [OCTheme success] : (cancelled ? [OCTheme textWeaker] : [OCTheme textWeak]);
        cell.accessoryView = markView;
    }
    cell.textLabel.text = content;
    cell.textLabel.font = [UIFont systemFontOfSize:16];
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.textColor = (completed || cancelled) ? [OCTheme textWeak] : [OCTheme textStrong];
    if ([priority isKindOfClass:[NSString class]] && priority.length) {
        cell.detailTextLabel.text = priority;
        cell.detailTextLabel.textColor = [OCTheme textWeak];
    } else {
        cell.detailTextLabel.text = nil;
    }
    return cell;
}

@end
