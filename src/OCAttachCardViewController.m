// OCAttachCardViewController - the + button's attach menu (see the header).
//
// The rows live in a stack view, not a table: the plain table's
// section header/footer padding added space the layout never
// asked for (a gap above the divider, and the last row pushed
// out of the card). The stack is exactly the rows plus the
// divider, and the preferred size is measured from the content,
// so the card hugs it with no blank space.
#import "OCAttachCardViewController.h"

static const CGFloat OCAttachRowHeight = 52;
static const CGFloat OCAttachVerticalPadding = 12;
static const CGFloat OCAttachDividerHeight = 11;
static const CGFloat OCAttachIconCircleSize = 44;
static const CGFloat OCAttachLeadingInset = 20;
static const CGFloat OCAttachIconLabelGap = 16;
static const CGFloat OCAttachTrailingInset = 24;
static const CGFloat OCAttachMinimumWidth = 264;

@interface OCAttachCardViewController ()
@property (nonatomic, strong) NSArray<NSDictionary *> *rows;
@end

@implementation OCAttachCardViewController

+ (UIFont *)labelFont {
    return [UIFont systemFontOfSize:19 weight:UIFontWeightBold];
}

// The card's size, measured from the content: width from the
// longest label plus the icon circle and insets, height from
// the four rows, the divider, and the vertical padding.
+ (CGSize)contentSizeForRows:(NSArray<NSDictionary *> *)rows {
    CGFloat longest = 0;
    NSDictionary *attrs = @{NSFontAttributeName: [self labelFont]};
    for (NSDictionary *row in rows) {
        CGFloat w = ceil([row[@"title"] sizeWithAttributes:attrs].width);
        if (w > longest) longest = w;
    }
    CGFloat width = OCAttachLeadingInset + OCAttachIconCircleSize + OCAttachIconLabelGap + longest + OCAttachTrailingInset;
    if (width < OCAttachMinimumWidth) width = OCAttachMinimumWidth;
    CGFloat height = 2 * OCAttachVerticalPadding + 4 * OCAttachRowHeight + OCAttachDividerHeight;
    return CGSizeMake(width, height);
}

- (instancetype)init {
    if ((self = [super init])) {
        _rows = @[
            @{@"title": @"Camera", @"icon": @"camera"},
            @{@"title": @"Photo or Video", @"icon": @"photo.on.rectangle"},
            @{@"title": @"Files", @"icon": @"doc"},
            @{@"title": @"Project file", @"icon": @"folder"},
        ];
        self.preferredContentSize = [OCAttachCardViewController contentSizeForRows:_rows];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    self.preferredContentSize = [OCAttachCardViewController contentSizeForRows:self.rows];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 0;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:OCAttachVerticalPadding],
        [stack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-OCAttachVerticalPadding],
    ]];

    for (NSUInteger i = 0; i < self.rows.count; i++) {
        if (i == 3) [stack addArrangedSubview:[self dividerView]];
        [stack addArrangedSubview:[self rowButtonForRow:self.rows[i] index:i]];
    }
}

// The divider between the phone rows and the project row:
// a hairline with a few points of air each side, nothing more.
- (UIView *)dividerView {
    UIView *wrap = [[UIView alloc] init];
    UIView *line = [[UIView alloc] init];
    line.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.16];
    line.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:line];
    [NSLayoutConstraint activateConstraints:@[
        [wrap.heightAnchor constraintEqualToConstant:OCAttachDividerHeight],
        [line.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:OCAttachLeadingInset],
        [line.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-OCAttachLeadingInset],
        [line.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor],
        [line.heightAnchor constraintEqualToConstant:1],
    ]];
    return wrap;
}

- (UIButton *)rowButtonForRow:(NSDictionary *)row index:(NSUInteger)index {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.tag = (NSInteger)index;
    button.accessibilityLabel = row[@"title"];
    [button addTarget:self action:@selector(rowTouchDown:) forControlEvents:UIControlEventTouchDown];
    [button addTarget:self action:@selector(rowTouchUp:) forControlEvents:UIControlEventTouchUpInside];
    [button addTarget:self action:@selector(rowTouchCancel:) forControlEvents:UIControlEventTouchUpOutside | UIControlEventTouchCancel];

    // Gray circular icon, like the reference card.
    UIView *iconCircle = [[UIView alloc] init];
    iconCircle.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.14];
    iconCircle.layer.cornerRadius = OCAttachIconCircleSize / 2;
    iconCircle.userInteractionEnabled = NO;
    iconCircle.translatesAutoresizingMaskIntoConstraints = NO;
    [button addSubview:iconCircle];
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:row[@"icon"]]];
    icon.tintColor = [UIColor whiteColor];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.userInteractionEnabled = NO;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [iconCircle addSubview:icon];

    UILabel *label = [[UILabel alloc] init];
    label.text = row[@"title"];
    label.font = [OCAttachCardViewController labelFont];
    label.textColor = [UIColor whiteColor];
    label.userInteractionEnabled = NO;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [button addSubview:label];

    [NSLayoutConstraint activateConstraints:@[
        [button.heightAnchor constraintEqualToConstant:OCAttachRowHeight],
        [iconCircle.leadingAnchor constraintEqualToAnchor:button.leadingAnchor constant:OCAttachLeadingInset],
        [iconCircle.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
        [iconCircle.widthAnchor constraintEqualToConstant:OCAttachIconCircleSize],
        [iconCircle.heightAnchor constraintEqualToConstant:OCAttachIconCircleSize],
        [icon.centerXAnchor constraintEqualToAnchor:iconCircle.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:iconCircle.centerYAnchor],
        [icon.widthAnchor constraintEqualToConstant:22],
        [icon.heightAnchor constraintEqualToConstant:22],
        [label.leadingAnchor constraintEqualToAnchor:iconCircle.trailingAnchor constant:OCAttachIconLabelGap],
        [label.centerYAnchor constraintEqualToAnchor:button.centerYAnchor],
        [label.trailingAnchor constraintEqualToAnchor:button.trailingAnchor constant:-OCAttachTrailingInset],
    ]];
    return button;
}

- (void)rowTouchDown:(UIButton *)button {
    button.backgroundColor = [[UIColor whiteColor] colorWithAlphaComponent:0.08];
}

- (void)rowTouchCancel:(UIButton *)button {
    button.backgroundColor = [UIColor clearColor];
}

- (void)rowTouchUp:(UIButton *)button {
    button.backgroundColor = [UIColor clearColor];
    if (self.selectionHandler) self.selectionHandler(self.rows[button.tag][@"title"]);
}

@end
