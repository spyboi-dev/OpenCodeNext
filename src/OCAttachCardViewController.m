// OCAttachCardViewController - the + button's attach menu (see the header).
#import "OCAttachCardViewController.h"

static const CGFloat OCAttachRowHeight = 56;

@interface OCAttachCardViewController () <UITableViewDataSource, UITableViewDelegate>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@end

@implementation OCAttachCardViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.sections = @[
        @[@{@"title": @"Camera", @"icon": @"camera"},
          @{@"title": @"Photo or Video", @"icon": @"photo.on.rectangle"},
          @{@"title": @"Files", @"icon": @"doc"}],
        @[@{@"title": @"Project file", @"icon": @"folder"},
          @{@"title": @"Paste", @"icon": @"doc.on.clipboard"}],
    ];
    // Five rows plus the section gap: the card sizes to this.
    self.preferredContentSize = CGSizeMake(0, 5 * OCAttachRowHeight + 24);

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = [UIColor clearColor];
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.scrollEnabled = NO;
    self.tableView.rowHeight = OCAttachRowHeight;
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
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    (void)tableView;
    return self.sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    (void)tableView;
    return self.sections[section].count;
}

- (CGFloat)tableView:(UITableView *)tableView heightForHeaderInSection:(NSInteger)section {
    (void)tableView;
    return section == 1 ? 24 : 0;
}

- (UIView *)tableView:(UITableView *)tableView viewForHeaderInSection:(NSInteger)section {
    (void)tableView;
    if (section != 1) return nil;
    // The divider between the phone rows and the project rows.
    UIView *wrap = [[UIView alloc] init];
    UIView *line = [[UIView alloc] init];
    line.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.16];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:line];
    [NSLayoutConstraint activateConstraints:@[
        [line.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:20],
        [line.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-20],
        [line.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor],
        [line.heightAnchor constraintEqualToConstant:1],
    ]];
    return wrap;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"AttachCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellID];
        cell.backgroundColor = [UIColor clearColor];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    NSDictionary *row = self.sections[indexPath.section][indexPath.row];
    for (UIView *v in cell.contentView.subviews) [v removeFromSuperview];

    // Gray circular icon, like the reference card.
    UIView *iconCircle = [[UIView alloc] init];
    iconCircle.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.14];
    iconCircle.layer.cornerRadius = 22;
    iconCircle.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:iconCircle];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:row[@"icon"]]];
    icon.tintColor = [UIColor whiteColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [iconCircle addSubview:icon];

    UILabel *label = [[UILabel alloc] init];
    label.text = row[@"title"];
    label.font = [UIFont systemFontOfSize:19 weight:UIFontWeightBold];
    label.textColor = [UIColor whiteColor];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:label];

    [NSLayoutConstraint activateConstraints:@[
        [iconCircle.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:20],
        [iconCircle.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [iconCircle.widthAnchor constraintEqualToConstant:44],
        [iconCircle.heightAnchor constraintEqualToConstant:44],
        [icon.centerXAnchor constraintEqualToAnchor:iconCircle.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:iconCircle.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:22],
        [icon.heightAnchor constraintEqualToConstant:22],
        [label.leadingAnchor constraintEqualToAnchor:iconCircle.trailingAnchor constant:16],
        [label.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
    ]];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.selectionHandler) self.selectionHandler(self.sections[indexPath.section][indexPath.row][@"title"]);
}

@end
