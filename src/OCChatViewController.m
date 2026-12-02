// OCChatViewController - native t3code-style chat (see the header).
#import "OCChatViewController.h"
#import "OCServerClient.h"
#import "OCSettings.h"
#import "OCUtil.h"
#import "OCTheme.h"
#import "OCModelPickerViewController.h"
#import "OCTodosViewController.h"
#import "OCChangesViewController.h"
#import "OCFilesViewController.h"
#import "OCTerminalViewController.h"
#import "OCGlassCardViewController.h"
#import "OCAttachCardViewController.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>

static const void *OCFormControlInfoKey = &OCFormControlInfoKey;

// A button whose touch target is larger than its visual bounds:
// the 32 pt glass circles keep their look but take touches
// like the 44 pt targets the HIG asks for.
@interface OCHitButton : UIButton
@end

@implementation OCHitButton
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    return CGRectContainsPoint(CGRectInset(self.bounds, -6, -6), point);
}
@end

// The glass container behind a composer button: the same
// expanded touch target as OCHitButton, so wrapping a button
// in it does not shrink the 44 pt target.
@interface OCHitView : UIView
@end

@implementation OCHitView
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    return CGRectContainsPoint(CGRectInset(self.bounds, -6, -6), point);
}
@end

static const void *OCGlassContainerKey = &OCGlassContainerKey;

@interface OCChatViewController () <UITableViewDataSource, UITableViewDelegate, OCServerEventDelegate, UITextViewDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate, PHPickerViewControllerDelegate, UIDocumentPickerDelegate>
@property (nonatomic, strong) NSDictionary *session;
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UIView *composerPill;
@property (nonatomic, strong) UIVisualEffectView *composerEffectView;
@property (nonatomic, strong) UITextView *composer;
@property (nonatomic, strong) UILabel *composerPlaceholder;
@property (nonatomic, strong) NSLayoutConstraint *composerHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *composerBottomConstraint;
@property (nonatomic, strong) UIButton *attachButton;
@property (nonatomic, strong) UIButton *modelChipButton;
@property (nonatomic, strong) UIButton *sendButton;
@property (nonatomic, strong) UIView *attachContainer;
@property (nonatomic, strong) UIView *modelChipContainer;
@property (nonatomic, strong) UIView *sendContainer;
@property (nonatomic, strong) UIView *attachmentsContainer;
@property (nonatomic, strong) UIStackView *attachmentsStack;
@property (nonatomic, strong) NSLayoutConstraint *attachmentsHeightConstraint;
@property (nonatomic, strong) NSMutableArray *pendingAttachments; // @{@"uri", @"name"}
@property (nonatomic, strong) UIView *errorBanner;
@property (nonatomic, strong) UILabel *errorBannerLabel;
@property (nonatomic, assign) NSInteger errorBannerToken;
@property (nonatomic, strong) NSArray *displayItems; // @{kind, role, text, detail, output, state, model, duration, key, ...}
@property (nonatomic, strong) NSArray *lastMessages; // raw message dicts from the last fetch, newest first
@property (nonatomic, strong) NSArray *pendingPermissions; // raw permission request dicts, shown as inline cards
@property (nonatomic, strong) NSArray *pendingForms; // raw form dicts (question tool), shown as inline cards
@property (nonatomic, strong) NSMutableDictionary *formAnswers; // formID -> {fieldKey: value} being edited
@property (nonatomic, assign) BOOL formEditing; // a form text field has focus; table reloads pause
@property (nonatomic, strong) OCServerClient *client;
@property (nonatomic, strong, nullable) NSTimer *pollTimer;
@property (nonatomic, assign) BOOL waitingForReply;
@property (nonatomic, strong) NSMutableSet *expandedKeys; // keys of expanded tool/reasoning/shell rows
@property (nonatomic, strong) NSMutableSet *expandedUserKeys; // keys of unfolded user bubbles
@property (nonatomic, copy, nullable) NSString *currentModelID;
@property (nonatomic, copy, nullable) NSString *currentModelName;
@property (nonatomic, copy, nullable) NSString *currentProviderID;
@property (nonatomic, assign) BOOL loadError;
@property (nonatomic, strong) UIView *pillsContainer;
@property (nonatomic, strong) UIStackView *pillsStack;
@property (nonatomic, strong) NSLayoutConstraint *pillsHeightConstraint;
@property (nonatomic, strong) UIButton *needsYouPill;
@property (nonatomic, strong) UIButton *todosPill;
@property (nonatomic, strong) UIButton *changesPill;
@property (nonatomic, strong) UIView *needsYouPillContainer;
@property (nonatomic, strong) UIView *todosPillContainer;
@property (nonatomic, strong) UIView *changesPillContainer;
@property (nonatomic, assign) NSInteger todosTotal;
@property (nonatomic, assign) NSInteger todosDone;
@property (nonatomic, assign) NSInteger diffFileCount;
@property (nonatomic, assign) BOOL hasReverted;
@end

@implementation OCChatViewController

- (instancetype)initWithSession:(NSDictionary *)session {
    if ((self = [super init])) {
        _session = session;
        _displayItems = @[];
        _pendingPermissions = @[];
        _pendingForms = @[];
        _formAnswers = [NSMutableDictionary dictionary];
        _pendingAttachments = [NSMutableArray array];
        _expandedKeys = [NSMutableSet set];
        _expandedUserKeys = [NSMutableSet set];
        self.hidesBottomBarWhenPushed = YES;
        NSString *title = session[@"title"];
        self.title = ([title isKindOfClass:[NSString class]] && title.length) ? title : @"New thread";
        id model = session[@"model"];
        if ([model isKindOfClass:[NSDictionary class]]) {
            if ([model[@"id"] isKindOfClass:[NSString class]]) _currentModelID = model[@"id"];
            if ([model[@"name"] isKindOfClass:[NSString class]]) _currentModelName = model[@"name"];
            if ([model[@"providerID"] isKindOfClass:[NSString class]]) _currentProviderID = model[@"providerID"];
        } else if ([model isKindOfClass:[NSString class]]) {
            _currentModelID = model;
        }
    }
    return self;
}

- (OCServerClient *)serverClient {
    if (!_client) {
        OCSettings *s = [OCSettings shared];
        _client = [[OCServerClient alloc] initWithServerURL:s.serverURL password:[s serverPassword]];
    }
    return _client;
}

- (NSString *)sessionID { return self.session[@"id"]; }

- (void)dealloc {
    [self.pollTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.client stopEventStream];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [OCTheme backgroundBase];

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.tableView.backgroundColor = [OCTheme backgroundBase];
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 80;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    // The list runs to the bottom of the screen, under the floating
    // glass composer: content passes behind the glass by design,
    // and updateChatInsets keeps the latest row above the composer.
    self.tableView.contentInset = UIEdgeInsetsMake(8, 0, 16, 0);
    [self.view addSubview:self.tableView];

    // Inline error banner: a short reason at the top of the thread
    // when a send, model pick or permission reply fails. It hides
    // itself after a few seconds; errorBannerToken keeps a stale
    // hide from dismissing a newer message.
    self.errorBanner = [[UIView alloc] init];
    self.errorBanner.backgroundColor = [OCTheme surfaceRaised];
    self.errorBanner.layer.borderColor = [OCTheme borderWeak].CGColor;
    self.errorBanner.layer.borderWidth = 1;
    self.errorBanner.layer.cornerRadius = 14;
    self.errorBanner.layer.shadowColor = [UIColor blackColor].CGColor;
    self.errorBanner.layer.shadowOffset = CGSizeMake(0, 4);
    self.errorBanner.layer.shadowRadius = 12;
    self.errorBanner.layer.shadowOpacity = 0.18;
    self.errorBanner.hidden = YES;
    self.errorBanner.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.errorBanner];
    self.errorBannerLabel = [[UILabel alloc] init];
    self.errorBannerLabel.font = [OCTheme scaledFontOfSize:14 weight:UIFontWeightMedium];
    self.errorBannerLabel.adjustsFontForContentSizeCategory = YES;
    self.errorBannerLabel.textColor = [OCTheme textStrong];
    self.errorBannerLabel.numberOfLines = 0;
    self.errorBannerLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self.errorBanner addSubview:self.errorBannerLabel];
    [NSLayoutConstraint activateConstraints:@[
        [self.errorBannerLabel.topAnchor constraintEqualToAnchor:self.errorBanner.topAnchor constant:10],
        [self.errorBannerLabel.leadingAnchor constraintEqualToAnchor:self.errorBanner.leadingAnchor constant:14],
        [self.errorBannerLabel.trailingAnchor constraintEqualToAnchor:self.errorBanner.trailingAnchor constant:-14],
        [self.errorBannerLabel.bottomAnchor constraintEqualToAnchor:self.errorBanner.bottomAnchor constant:-10],
    ]];

    [self buildComposer];
    [self buildPills];
    [self buildAttachmentsStrip];
    [self buildTopBarButtons];
    [self buildSessionMenu];

    [NSLayoutConstraint activateConstraints:@[
        [self.tableView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.tableView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.tableView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.tableView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [self.pillsContainer.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.pillsContainer.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.pillsContainer.bottomAnchor constraintEqualToAnchor:self.attachmentsContainer.topAnchor constant:-8],
        [self.attachmentsContainer.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.attachmentsContainer.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.attachmentsContainer.bottomAnchor constraintEqualToAnchor:self.composerPill.topAnchor constant:-8],
        [self.errorBanner.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
        [self.errorBanner.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.errorBanner.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
    ]];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillShowNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(keyboardWillChange:) name:UIKeyboardWillHideNotification object:nil];

    [self reloadMessages];
    [self refreshPills];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.serverClient.eventDelegate = self;
    [self.serverClient startEventStream];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.serverClient stopEventStream];
    [self stopPolling];
}

// Press feedback the moment a finger lands: a quick ease-out
// scale down, released back on lift. Transform-only, so it
// stays on the GPU and never fights layout. The glass
// container scales with the button, so the glass and its icon
// move as one control. Reduce Motion keeps the system
// highlight alone.
- (void)addPressFeedbackToButton:(UIButton *)button scale:(CGFloat)scale {
    objc_setAssociatedObject(button, @selector(addPressFeedbackToButton:scale:), @(scale), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [button addTarget:self action:@selector(pressFeedbackDown:) forControlEvents:UIControlEventTouchDown];
    [button addTarget:self action:@selector(pressFeedbackUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
}

- (void)pressFeedbackDown:(UIButton *)button {
    if (UIAccessibilityIsReduceMotionEnabled()) return;
    NSNumber *scale = objc_getAssociatedObject(button, @selector(addPressFeedbackToButton:scale:));
    CGFloat s = scale ? scale.doubleValue : 0.97;
    UIView *target = objc_getAssociatedObject(button, OCGlassContainerKey) ?: button;
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        target.transform = CGAffineTransformMakeScale(s, s);
    } completion:nil];
}

- (void)pressFeedbackUp:(UIButton *)button {
    UIView *target = objc_getAssociatedObject(button, OCGlassContainerKey) ?: button;
    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionBeginFromCurrentState animations:^{
        target.transform = CGAffineTransformIdentity;
    } completion:nil];
}

// One Liquid Glass surface behind a composer button's icon or
// label. The glass is a sibling behind the button inside a
// shared container, never a subview of the button itself: a
// button re-inserts its own image and label during layout,
// which leaves a glass subview rendering over the icon and
// washing it out. With the glass behind and the clear button
// above it, the icon and label stay crisp on the glass, like
// Grok's buttons. The glass takes no touches, so the button
// keeps its normal target, highlight, and accessibility
// behaviour. Older iOS has no glass effect, so the surface
// falls back to a translucent theme fill.
- (UIView *)wrapButtonInGlassContainer:(UIButton *)button cornerRadius:(CGFloat)cornerRadius {
    // The button is pinned to the container by constraints, so
    // its autoresizing mask must not generate constraints of its
    // own. A button left with mask translation on keeps the
    // zero frame it was created with and its icon never shows.
    button.translatesAutoresizingMaskIntoConstraints = NO;
    OCHitView *container = [[OCHitView alloc] init];
    container.layer.cornerRadius = cornerRadius;
    container.clipsToBounds = YES;
    container.translatesAutoresizingMaskIntoConstraints = NO;

    UIVisualEffectView *glass = [OCTheme liquidGlassEffectView];
    if (!glass.effect) glass.backgroundColor = [OCTheme composerControlBackground];
    glass.layer.cornerRadius = cornerRadius;
    glass.clipsToBounds = YES;
    glass.userInteractionEnabled = NO;
    [container addSubview:glass];
    [container addSubview:button];
    [NSLayoutConstraint activateConstraints:@[
        [glass.topAnchor constraintEqualToAnchor:container.topAnchor],
        [glass.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [glass.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [glass.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
        [button.topAnchor constraintEqualToAnchor:container.topAnchor],
        [button.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
        [button.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
        [button.bottomAnchor constraintEqualToAnchor:container.bottomAnchor],
    ]];
    objc_setAssociatedObject(button, OCGlassContainerKey, container, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return container;
}

// The composer, like the reference's: a rounded glass pill
// (radius 28) with the editor on top and a toolbar row under it —
// a glass + button, a glass model chip (model name and chevron,
// no icon), and the glass send button on the right. The pill and
// its controls are real Liquid Glass (UIGlassEffect, iOS 26+),
// not a blur: chat content scrolling behind shows through them
// like the reference video. The content views sit on top of
// the glass effect views, never under them. On older iOS there
// is no glass; the pill falls back to an opaque raised surface
// and the controls to translucent theme fills so the text stays
// readable.
- (void)buildComposer {
    self.composerPill = [[UIView alloc] init];
    self.composerPill.backgroundColor = [UIColor clearColor];
    self.composerPill.layer.borderColor = [OCTheme borderWeak].CGColor;
    self.composerPill.layer.borderWidth = 1;
    self.composerPill.layer.cornerRadius = 28;
    self.composerPill.clipsToBounds = YES;
    self.composerPill.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.composerPill];

    self.composerEffectView = [OCTheme liquidGlassEffectView];
    if (!self.composerEffectView.effect) self.composerPill.backgroundColor = [OCTheme surfaceRaised];
    [self.composerPill addSubview:self.composerEffectView];
    [NSLayoutConstraint activateConstraints:@[
        [self.composerEffectView.topAnchor constraintEqualToAnchor:self.composerPill.topAnchor],
        [self.composerEffectView.leadingAnchor constraintEqualToAnchor:self.composerPill.leadingAnchor],
        [self.composerEffectView.trailingAnchor constraintEqualToAnchor:self.composerPill.trailingAnchor],
        [self.composerEffectView.bottomAnchor constraintEqualToAnchor:self.composerPill.bottomAnchor],
    ]];
    UIView *content = self.composerEffectView.contentView;

    self.composer = [[UITextView alloc] init];
    self.composer.backgroundColor = [UIColor clearColor];
    self.composer.font = [OCTheme scaledFontOfSize:17 weight:UIFontWeightRegular];
    self.composer.adjustsFontForContentSizeCategory = YES;
    self.composer.textColor = [OCTheme textStrong];
    self.composer.delegate = self;
    self.composer.scrollEnabled = NO;
    self.composer.textContainerInset = UIEdgeInsetsMake(10, 6, 2, 6);
    self.composer.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:self.composer];

    self.composerPlaceholder = [[UILabel alloc] init];
    self.composerPlaceholder.text = @"Ask anything";
    self.composerPlaceholder.font = [OCTheme scaledFontOfSize:17 weight:UIFontWeightRegular];
    self.composerPlaceholder.adjustsFontForContentSizeCategory = YES;
    self.composerPlaceholder.textColor = [OCTheme textBase];
    self.composerPlaceholder.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:self.composerPlaceholder];

    // Grok's + is a glass circle with a small white + on top,
    // not a solid filled disc.
    self.attachButton = [OCHitButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *plusConfig = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightMedium];
    [self.attachButton setImage:[UIImage systemImageNamed:@"plus" withConfiguration:plusConfig] forState:UIControlStateNormal];
    self.attachButton.tintColor = [OCTheme textStrong];
    self.attachButton.backgroundColor = [UIColor clearColor];
    self.attachButton.layer.cornerRadius = 16;
    self.attachButton.clipsToBounds = YES;
    self.attachButton.accessibilityLabel = @"Attach";
    [self.attachButton addTarget:self action:@selector(attachButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    self.attachButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.attachContainer = [self wrapButtonInGlassContainer:self.attachButton cornerRadius:16];
    [content addSubview:self.attachContainer];
    [self addPressFeedbackToButton:self.attachButton scale:0.92];

    // The model chip is a glass pill, like Grok's mode chip:
    // the model name and chevron sit inside a capsule surface.
    self.modelChipButton = [OCHitButton buttonWithType:UIButtonTypeSystem];
    [self.modelChipButton setTitle:[self modelChipTitle] forState:UIControlStateNormal];
    self.modelChipButton.titleLabel.font = [OCTheme scaledFontOfSize:15 weight:UIFontWeightSemibold];
    self.modelChipButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    self.modelChipButton.titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.modelChipButton setTitleColor:[OCTheme textStrong] forState:UIControlStateNormal];
    self.modelChipButton.tintColor = [OCTheme textStrong];
    self.modelChipButton.backgroundColor = [UIColor clearColor];
    self.modelChipButton.layer.cornerRadius = 16;
    self.modelChipButton.clipsToBounds = YES;
    self.modelChipButton.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    self.modelChipButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
    self.modelChipButton.accessibilityLabel = @"Choose model";
    [self.modelChipButton addTarget:self action:@selector(pickModel) forControlEvents:UIControlEventTouchUpInside];
    self.modelChipButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.modelChipContainer = [self wrapButtonInGlassContainer:self.modelChipButton cornerRadius:16];
    [content addSubview:self.modelChipContainer];
    [self addPressFeedbackToButton:self.modelChipButton scale:0.96];

    // The send control is a glass circle too. Its icon stays the
    // regular up arrow; updateSendButton only dims the whole
    // control when there is nothing to send.
    self.sendButton = [OCHitButton buttonWithType:UIButtonTypeSystem];
    self.sendButton.backgroundColor = [UIColor clearColor];
    self.sendButton.layer.cornerRadius = 16;
    self.sendButton.clipsToBounds = YES;
    self.sendButton.accessibilityLabel = @"Send";
    self.sendButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.sendButton addTarget:self action:@selector(sendTapped) forControlEvents:UIControlEventTouchUpInside];
    self.sendContainer = [self wrapButtonInGlassContainer:self.sendButton cornerRadius:16];
    [content addSubview:self.sendContainer];
    [self addPressFeedbackToButton:self.sendButton scale:0.92];
    [self updateSendButton];

    // One line tall to start; grows with the text to four lines.
    self.composerHeightConstraint = [self.composer.heightAnchor constraintEqualToConstant:40];
    self.composerBottomConstraint = [self.composerPill.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-8];
    [NSLayoutConstraint activateConstraints:@[
        [self.composerPill.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [self.composerPill.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        self.composerBottomConstraint,
        [self.composer.topAnchor constraintEqualToAnchor:content.topAnchor constant:6],
        [self.composer.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:10],
        [self.composer.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-10],
        self.composerHeightConstraint,
        [self.composerPlaceholder.leadingAnchor constraintEqualToAnchor:self.composer.leadingAnchor constant:11],
        [self.composerPlaceholder.centerYAnchor constraintEqualToAnchor:self.composer.centerYAnchor],
        [self.attachContainer.topAnchor constraintEqualToAnchor:self.composer.bottomAnchor constant:2],
        [self.attachContainer.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [self.attachContainer.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-10],
        [self.attachContainer.widthAnchor constraintEqualToConstant:32],
        [self.attachContainer.heightAnchor constraintEqualToConstant:32],
        [self.modelChipContainer.centerYAnchor constraintEqualToAnchor:self.attachContainer.centerYAnchor],
        [self.modelChipContainer.leadingAnchor constraintEqualToAnchor:self.attachContainer.trailingAnchor constant:8],
        [self.modelChipContainer.trailingAnchor constraintLessThanOrEqualToAnchor:self.sendContainer.leadingAnchor constant:-8],
        [self.modelChipContainer.heightAnchor constraintEqualToConstant:32],
        [self.sendContainer.centerYAnchor constraintEqualToAnchor:self.attachContainer.centerYAnchor],
        [self.sendContainer.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [self.sendContainer.widthAnchor constraintEqualToConstant:32],
        [self.sendContainer.heightAnchor constraintEqualToConstant:32],
    ]];
}

// The pending-attachments strip: small chips with a remove (x),
// above the composer pill and below the pills, only when there is
// something attached. The inset measured to the pills' top already
// covers it.
- (void)buildAttachmentsStrip {
    self.attachmentsContainer = [[UIView alloc] init];
    self.attachmentsContainer.translatesAutoresizingMaskIntoConstraints = NO;
    self.attachmentsContainer.hidden = YES;
    [self.view addSubview:self.attachmentsContainer];

    self.attachmentsStack = [[UIStackView alloc] init];
    self.attachmentsStack.axis = UILayoutConstraintAxisHorizontal;
    self.attachmentsStack.spacing = 8;
    self.attachmentsStack.alignment = UIStackViewAlignmentCenter;
    self.attachmentsStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.attachmentsContainer addSubview:self.attachmentsStack];

    self.attachmentsHeightConstraint = [self.attachmentsContainer.heightAnchor constraintEqualToConstant:0];
    [NSLayoutConstraint activateConstraints:@[
        self.attachmentsHeightConstraint,
        [self.attachmentsStack.leadingAnchor constraintEqualToAnchor:self.attachmentsContainer.leadingAnchor constant:16],
        [self.attachmentsStack.trailingAnchor constraintLessThanOrEqualToAnchor:self.attachmentsContainer.trailingAnchor constant:-16],
        [self.attachmentsStack.centerYAnchor constraintEqualToAnchor:self.attachmentsContainer.centerYAnchor],
        [self.attachmentsStack.heightAnchor constraintEqualToConstant:28],
    ]];
}

- (void)updateAttachmentsStrip {
    for (UIView *v in self.attachmentsStack.arrangedSubviews) {
        [self.attachmentsStack removeArrangedSubview:v];
        [v removeFromSuperview];
    }
    for (NSInteger i = 0; i < (NSInteger)self.pendingAttachments.count; i++) {
        [self.attachmentsStack addArrangedSubview:[self attachmentChipWithName:self.pendingAttachments[i][@"name"] index:i]];
    }
    BOOL any = self.pendingAttachments.count > 0;
    self.attachmentsHeightConstraint.constant = any ? 36 : 0;
    self.attachmentsContainer.hidden = !any;
    [self updateChatInsets];
}

- (UIView *)attachmentChipWithName:(NSString *)name index:(NSInteger)index {
    UIView *chip = [[UIView alloc] init];
    chip.backgroundColor = [OCTheme surfaceRaised];
    chip.layer.borderColor = [OCTheme borderWeak].CGColor;
    chip.layer.borderWidth = 1;
    chip.layer.cornerRadius = 14;
    chip.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *label = [[UILabel alloc] init];
    label.text = name;
    label.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    label.textColor = [OCTheme textStrong];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [chip addSubview:label];
    UIButton *remove = [UIButton buttonWithType:UIButtonTypeSystem];
    [remove setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    remove.tintColor = [OCTheme textBase];
    remove.tag = index;
    [remove addTarget:self action:@selector(removeAttachmentTapped:) forControlEvents:UIControlEventTouchUpInside];
    remove.translatesAutoresizingMaskIntoConstraints = NO;
    [chip addSubview:remove];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:chip.leadingAnchor constant:12],
        [label.centerYAnchor constraintEqualToAnchor:chip.centerYAnchor],
        [label.widthAnchor constraintLessThanOrEqualToConstant:180],
        [remove.leadingAnchor constraintEqualToAnchor:label.trailingAnchor constant:6],
        [remove.trailingAnchor constraintEqualToAnchor:chip.trailingAnchor constant:-8],
        [remove.centerYAnchor constraintEqualToAnchor:chip.centerYAnchor],
        [remove.widthAnchor constraintEqualToConstant:16],
        [remove.heightAnchor constraintEqualToConstant:16],
        [chip.heightAnchor constraintEqualToConstant:28],
    ]];
    return chip;
}

- (void)removeAttachmentTapped:(UIButton *)sender {
    NSInteger index = sender.tag;
    if (index < 0 || index >= (NSInteger)self.pendingAttachments.count) return;
    [self.pendingAttachments removeObjectAtIndex:index];
    [self updateAttachmentsStrip];
}

- (void)addPendingAttachmentWithURI:(NSString *)uri name:(NSString *)name {
    [self.pendingAttachments addObject:@{@"uri": uri ?: @"", @"name": name ?: @"file"}];
    [self updateAttachmentsStrip];
}

// A circular Liquid Glass button for the top bar. The icon
// is its own image view centred above the glass, and the
// button is a clear overlay on top of both that takes the
// taps. The icon does not ride on the button's image view:
// a button manages that view itself during layout, and in a
// bar button item's custom view the result was two blank
// circles with no icon showing. 40 pt across, with the
// container's expanded touch target.
- (UIButton *)glassCircleButtonWithSymbolName:(NSString *)symbolName accessibilityLabel:(NSString *)accessibilityLabel {
    OCHitButton *button = [OCHitButton buttonWithType:UIButtonTypeSystem];
    button.backgroundColor = [UIColor clearColor];
    button.layer.cornerRadius = 20;
    button.clipsToBounds = YES;
    button.accessibilityLabel = accessibilityLabel;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    UIView *container = [self wrapButtonInGlassContainer:button cornerRadius:20];

    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightSemibold];
    UIImage *symbol = [[UIImage systemImageNamed:symbolName withConfiguration:config] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    UIImageView *iconView = [[UIImageView alloc] initWithImage:symbol];
    iconView.tintColor = [OCTheme textStrong];
    iconView.contentMode = UIViewContentModeCenter;
    iconView.userInteractionEnabled = NO;
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    [container addSubview:iconView];
    [container bringSubviewToFront:button];
    [NSLayoutConstraint activateConstraints:@[
        [container.widthAnchor constraintEqualToConstant:40],
        [container.heightAnchor constraintEqualToConstant:40],
        [iconView.centerXAnchor constraintEqualToAnchor:container.centerXAnchor],
        [iconView.centerYAnchor constraintEqualToAnchor:container.centerYAnchor],
    ]];
    [self addPressFeedbackToButton:button scale:0.92];
    return button;
}

- (UIBarButtonItem *)barItemWithGlassButton:(UIButton *)button {
    UIView *container = objc_getAssociatedObject(button, OCGlassContainerKey) ?: button;
    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithCustomView:container];
    // The button carries its own glass; opt out of the system's
    // shared bar background (iOS 26) so the glass is not doubled.
    if ([item respondsToSelector:@selector(setHidesSharedBackground:)]) {
        [item setValue:@YES forKey:@"hidesSharedBackground"];
    }
    return item;
}

// The top bar, like Muse's: a glass circle with the 3-line
// icon on the left and a glass circle with three dots on the
// right, the title centred between them. The left button
// still goes back to the session list; the right one opens
// the session menu (buildSessionMenu). No call button.
- (void)buildTopBarButtons {
    self.navigationItem.hidesBackButton = YES;
    UIButton *backButton = [self glassCircleButtonWithSymbolName:@"line.3.horizontal" accessibilityLabel:@"Back"];
    [backButton addTarget:self action:@selector(backTapped) forControlEvents:UIControlEventTouchUpInside];
    self.navigationItem.leftBarButtonItem = [self barItemWithGlassButton:backButton];
    self.navigationController.interactivePopGestureRecognizer.enabled = YES;
}

- (void)backTapped {
    [self.navigationController popViewControllerAnimated:YES];
}

// The session menu: Review changes, Todos, Files, Terminal,
// Fork session, Revert — OpenCode Mobile's session actions, in
// the top bar instead of scattered buttons.
- (void)buildSessionMenu {
    __weak typeof(self) weakSelf = self;
    UIMenu *menu = [UIMenu menuWithTitle:@"" children:@[
        [UIAction actionWithTitle:@"Review changes" image:[UIImage systemImageNamed:@"arrow.triangle.2.circlepath"] identifier:nil handler:^(__kindof UIAction * _Nonnull action) { (void)action; [weakSelf showChanges]; }],
        [UIAction actionWithTitle:@"Todos" image:[UIImage systemImageNamed:@"checklist"] identifier:nil handler:^(__kindof UIAction * _Nonnull action) { (void)action; [weakSelf showTodos]; }],
        [UIAction actionWithTitle:@"Files" image:[UIImage systemImageNamed:@"folder"] identifier:nil handler:^(__kindof UIAction * _Nonnull action) { (void)action; [weakSelf showFiles]; }],
        [UIAction actionWithTitle:@"Terminal" image:[UIImage systemImageNamed:@"terminal"] identifier:nil handler:^(__kindof UIAction * _Nonnull action) { (void)action; [weakSelf showTerminal]; }],
        [UIAction actionWithTitle:@"Fork session" image:[UIImage systemImageNamed:@"arrow.branch"] identifier:nil handler:^(__kindof UIAction * _Nonnull action) { (void)action; [weakSelf forkSession]; }],
        [UIAction actionWithTitle:@"Revert" image:[UIImage systemImageNamed:@"arrow.uturn.backward"] identifier:nil handler:^(__kindof UIAction * _Nonnull action) { (void)action; [weakSelf revertSession]; }],
    ]];
    UIButton *menuButton = [self glassCircleButtonWithSymbolName:@"ellipsis" accessibilityLabel:@"Session menu"];
    menuButton.menu = menu;
    menuButton.showsMenuAsPrimaryAction = YES;
    self.navigationItem.rightBarButtonItem = [self barItemWithGlassButton:menuButton];
}

// The pills above the composer: "Needs you" while a permission
// waits, "Todos" with the done count, "Review changes" with the
// changed-file count. Only the pills with something to show are
// visible; the row collapses to zero height when there are none.
- (void)buildPills {
    self.pillsContainer = [[UIView alloc] init];
    self.pillsContainer.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.pillsContainer];

    self.pillsStack = [[UIStackView alloc] init];
    self.pillsStack.axis = UILayoutConstraintAxisHorizontal;
    self.pillsStack.spacing = 8;
    self.pillsStack.alignment = UIStackViewAlignmentCenter;
    self.pillsStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.pillsContainer addSubview:self.pillsStack];

    self.needsYouPill = [self pillButtonWithTitle:@"" action:@selector(needsYouPillTapped)];
    self.todosPill = [self pillButtonWithTitle:@"" action:@selector(todosPillTapped)];
    self.changesPill = [self pillButtonWithTitle:@"" action:@selector(changesPillTapped)];
    self.needsYouPillContainer = [self wrapButtonInGlassContainer:self.needsYouPill cornerRadius:16];
    self.todosPillContainer = [self wrapButtonInGlassContainer:self.todosPill cornerRadius:16];
    self.changesPillContainer = [self wrapButtonInGlassContainer:self.changesPill cornerRadius:16];
    self.needsYouPillContainer.hidden = YES;
    self.todosPillContainer.hidden = YES;
    self.changesPillContainer.hidden = YES;
    [self.pillsStack addArrangedSubview:self.needsYouPillContainer];
    [self.pillsStack addArrangedSubview:self.todosPillContainer];
    [self.pillsStack addArrangedSubview:self.changesPillContainer];

    self.pillsHeightConstraint = [self.pillsContainer.heightAnchor constraintEqualToConstant:0];
    [NSLayoutConstraint activateConstraints:@[
        self.pillsHeightConstraint,
        [self.pillsStack.leadingAnchor constraintEqualToAnchor:self.pillsContainer.leadingAnchor constant:16],
        [self.pillsStack.trailingAnchor constraintLessThanOrEqualToAnchor:self.pillsContainer.trailingAnchor constant:-16],
        [self.pillsStack.centerYAnchor constraintEqualToAnchor:self.pillsContainer.centerYAnchor],
        [self.pillsStack.heightAnchor constraintEqualToConstant:32],
    ]];
}

- (UIButton *)pillButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *button = [OCHitButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [OCTheme scaledFontOfSize:13 weight:UIFontWeightMedium];
    button.titleLabel.adjustsFontForContentSizeCategory = YES;
    button.backgroundColor = [UIColor clearColor];
    button.layer.borderColor = [OCTheme borderWeak].CGColor;
    button.layer.borderWidth = 1;
    button.layer.cornerRadius = 16;
    button.clipsToBounds = YES;
    button.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    [button setTitleColor:[OCTheme textBase] forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self addPressFeedbackToButton:button scale:0.96];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    return button;
}

- (void)needsYouPillTapped { [self scrollToFirstPermission]; }
- (void)todosPillTapped { [self showTodos]; }
- (void)changesPillTapped { [self showChanges]; }

// Todos and diff counts drive the pills. Refreshed when the
// thread loads and after a turn finishes, not on every poll.
- (void)refreshPills {
    __weak typeof(self) weakSelf = self;
    [[self serverClient] fetchTodosForSession:self.sessionID completion:^(NSArray *todos, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || error) return;
        strongSelf.todosTotal = (todos ?: @[]).count;
        NSInteger done = 0;
        for (NSDictionary *todo in todos ?: @[]) {
            if ([todo[@"status"] isEqualToString:@"completed"]) done++;
        }
        strongSelf.todosDone = done;
        [[strongSelf serverClient] fetchDiffForSession:strongSelf.sessionID completion:^(NSArray *diff, NSError *error2) {
            if (!strongSelf || error2) return;
            strongSelf.diffFileCount = (diff ?: @[]).count;
            [strongSelf updatePills];
        }];
    }];
}

- (void)updatePills {
    NSInteger needsYouCount = self.pendingPermissions.count + self.pendingForms.count;
    BOOL needsYou = needsYouCount > 0;
    [self.needsYouPill setTitle:[NSString stringWithFormat:@"Needs you · %ld", (long)needsYouCount] forState:UIControlStateNormal];
    self.needsYouPillContainer.hidden = !needsYou;
    if (needsYou) {
        // Amber, the reference's needs-you hint: tinted fill,
        // amber text, amber border.
        self.needsYouPill.backgroundColor = [[OCTheme warning] colorWithAlphaComponent:0.12];
        self.needsYouPill.layer.borderColor = [[OCTheme warning] colorWithAlphaComponent:0.4].CGColor;
        [self.needsYouPill setTitleColor:[OCTheme warning] forState:UIControlStateNormal];
    }
    BOOL hasTodos = self.todosTotal > 0;
    [self.todosPill setTitle:[NSString stringWithFormat:@"Todos · %ld of %ld", (long)self.todosDone, (long)self.todosTotal] forState:UIControlStateNormal];
    self.todosPillContainer.hidden = !hasTodos;
    BOOL hasChanges = self.diffFileCount > 0;
    [self.changesPill setTitle:[NSString stringWithFormat:@"Review changes · %ld file%@", (long)self.diffFileCount, self.diffFileCount == 1 ? @"" : @"s"] forState:UIControlStateNormal];
    self.changesPillContainer.hidden = !hasChanges;
    self.pillsHeightConstraint.constant = (needsYou || hasTodos || hasChanges) ? 36 : 0;
    self.pillsContainer.hidden = !(needsYou || hasTodos || hasChanges);
    [self updateChatInsets];
}

- (void)scrollToFirstPermission {
    for (NSInteger i = 0; i < (NSInteger)self.displayItems.count; i++) {
        NSString *kind = self.displayItems[i][@"kind"];
        if ([kind isEqualToString:@"permission"] || [kind isEqualToString:@"form"]) {
            [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:i inSection:0] atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
            return;
        }
    }
}

- (void)showTodos {
    OCTodosViewController *vc = [[OCTodosViewController alloc] initWithSessionID:self.sessionID];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)showChanges {
    OCChangesViewController *vc = [[OCChangesViewController alloc] initWithSessionID:self.sessionID];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)showFiles {
    OCFilesViewController *vc = [[OCFilesViewController alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)showTerminal {
    OCTerminalViewController *vc = [[OCTerminalViewController alloc] initWithSessionID:self.sessionID];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)forkSession {
    __weak typeof(self) weakSelf = self;
    [[self serverClient] forkSession:self.sessionID completion:^(NSDictionary *session, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error || !session[@"id"]) { [strongSelf showError:error ?: [NSError errorWithDomain:@"OC" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"Could not fork this session"}]]; return; }
        OCChatViewController *chat = [[OCChatViewController alloc] initWithSession:session];
        [strongSelf.navigationController pushViewController:chat animated:YES];
    }];
}

- (void)revertSession {
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:@"Revert changes?" message:@"This undoes everything this session changed. The files go back to how they were before it started." preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [confirm addAction:[UIAlertAction actionWithTitle:@"Revert" style:UIAlertActionStyleDestructive handler:^(UIAlertAction * _Nonnull action) {
        (void)action;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [[strongSelf serverClient] revertSession:strongSelf.sessionID completion:^(NSError *error) {
            if (error) { [strongSelf showError:error]; return; }
            strongSelf.hasReverted = YES;
            [strongSelf reloadMessages];
            [strongSelf refreshPills];
        }];
    }]];
    [confirm addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (NSString *)modelChipTitle {
    return [[self shortModelLabel] stringByAppendingString:@"  ⌄"];
}

// The chip shows only the base model name and version, not
// the full name: trailing variant and tier words (Free,
// Alpha, Flash, Beta, Preview, Super, VL, Instruct, Chat,
// Turbo, Mini, Pro) are dropped, however many stack up, so
// "DeepSeek V4.1 Flash Free" reads "DeepSeek V4.1" and
// "Nemotron 3.5 Super VL Free" reads "Nemotron 3.5". Size
// tokens that are part of the name (40B, 70B) stay. When no
// display name is known yet the id is tidied into words
// first ("deepseek-v4.1-flash-free" -> "Deepseek V4.1"). A
// label that is still long truncates with an ellipsis. The
// full name stays in the Model picker card.
- (NSString *)shortModelLabel {
    NSString *source = nil;
    BOOL fromID = NO;
    if (self.currentModelName.length) {
        source = [self.currentModelName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    } else if (self.currentModelID.length) {
        source = self.currentModelID;
        fromID = YES;
    }
    if (!source.length) return @"Choose a model";

    NSMutableArray<NSString *> *words = [NSMutableArray array];
    NSCharacterSet *separators = [NSCharacterSet characterSetWithCharactersInString:@"-_ \t"];
    for (NSString *token in [source componentsSeparatedByCharactersInSet:separators]) {
        if (!token.length) continue;
        [words addObject:fromID ? [token capitalizedString] : token];
    }

    NSSet<NSString *> *variants = [NSSet setWithArray:@[@"free", @"alpha", @"flash", @"beta", @"preview", @"super", @"vl", @"instruct", @"chat", @"turbo", @"mini", @"pro"]];
    NSCharacterSet *nonAlphanumeric = [[NSCharacterSet alphanumericCharacterSet] invertedSet];
    while (words.count > 1) {
        NSString *key = [[words.lastObject lowercaseString] stringByTrimmingCharactersInSet:nonAlphanumeric];
        if (![variants containsObject:key]) break;
        [words removeLastObject];
    }

    NSString *label = [words componentsJoinedByString:@" "];
    if (!label.length) return @"Choose a model";
    if (label.length > 24) label = [[label substringToIndex:23] stringByAppendingString:@"…"];
    return label;
}

// The send button: a glass circle with the regular send icon
// (an up arrow). While a reply is in flight it shows a stop
// square instead; with no text the glass and arrow are dimmed
// and disabled, but the up arrow stays — there is no voice state.
- (void)updateSendButton {
    BOOL hasText = [self.composer.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length > 0;
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:self.waitingForReply ? 13 : 15
                                                                                        weight:UIImageSymbolWeightSemibold];
    UIImage *icon = [UIImage systemImageNamed:self.waitingForReply ? @"stop.fill" : @"arrow.up" withConfiguration:config];
    [self.sendButton setImage:icon forState:UIControlStateNormal];
    self.sendButton.tintColor = [OCTheme textStrong];
    self.sendButton.accessibilityLabel = self.waitingForReply ? @"Stop" : @"Send";
    BOOL active = self.waitingForReply || hasText;
    self.sendButton.enabled = active;
    self.sendContainer.alpha = active ? 1.0 : 0.4;
}

- (void)keyboardWillChange:(NSNotification *)note {
    NSDictionary *info = note.userInfo;
    CGRect endFrame = [info[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGRect inView = [self.view convertRect:endFrame fromView:nil];
    CGFloat overlap = MAX(0, self.view.bounds.size.height - inView.origin.y);
    NSTimeInterval duration = [info[UIKeyboardAnimationDurationUserInfoKey] doubleValue];
    // The pill already sits 8 pt above the safe area; the keyboard
    // replaces that margin while it is up.
    CGFloat safeBottom = self.view.safeAreaInsets.bottom;
    self.composerBottomConstraint.constant = -(overlap > 0 ? overlap - safeBottom + 8 : 8);
    [UIView animateWithDuration:duration animations:^{
        [self.view layoutIfNeeded];
    }];
}

#pragma mark - UITextViewDelegate

- (void)textViewDidChange:(UITextView *)textView {
    self.composerPlaceholder.hidden = textView.text.length > 0;
    // Grow with the text to four lines, then scroll inside.
    CGFloat lineHeight = textView.font.lineHeight;
    CGFloat contentHeight = textView.contentSize.height;
    CGFloat wanted = MIN(contentHeight, lineHeight * 4 + 12);
    wanted = MAX(wanted, 40);
    self.composerHeightConstraint.constant = wanted;
    textView.scrollEnabled = contentHeight > lineHeight * 4 + 12;
    [self updateSendButton];
    [self updateChatInsets];
}

// The thread runs under the floating glass composer, so its
// bottom inset is the distance from the top of the pills container
// to the bottom of the screen, plus 8. That covers the composer
// height, the pills height, the attach strip, and the bottom safe
// area — and it grows to include the keyboard when it is up,
// because the composer and pills move up with it. Recomputed on
// every layout pass and after anything above the composer changes
// height, so the latest row always stays reachable above the
// composer and a swipe up can reach the very latest content.
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateChatInsets];
}

- (void)updateChatInsets {
    if (!self.pillsContainer || !self.pillsContainer.frame.origin.y) return;
    CGFloat bottom = self.view.bounds.size.height - self.pillsContainer.frame.origin.y + 8;
    UIEdgeInsets inset = UIEdgeInsetsMake(0, 0, bottom, 0);
    self.tableView.contentInset = inset;
    self.tableView.scrollIndicatorInsets = inset;
}

#pragma mark - Messages

// 2.3.0 tool output: state.content is [{type:"text",text} |
// {type:"file",uri,mime,name}]. Join the text parts; a file part
// renders as its name (or URI).
+ (NSString *)textFromToolContent:(id)content {
    if (![content isKindOfClass:[NSArray class]]) return @"";
    NSMutableArray *parts = [NSMutableArray array];
    for (id raw in (NSArray *)content) {
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *c = raw;
        if ([c[@"type"] isEqualToString:@"text"] && [c[@"text"] isKindOfClass:[NSString class]]) {
            [parts addObject:c[@"text"]];
        } else if ([c[@"type"] isEqualToString:@"file"]) {
            NSString *name = c[@"name"];
            if (![name isKindOfClass:[NSString class]] || !name.length) name = c[@"uri"];
            if ([name isKindOfClass:[NSString class]] && name.length) [parts addObject:[NSString stringWithFormat:@"[file: %@]", name]];
        }
    }
    return [parts componentsJoinedByString:@"\n"];
}

// A tool row's title: the server's own title when a state
// carries one, else a readable name for the tool. The bare tool
// id ("question", "todowrite") is what made rows read as
// generic labels.
+ (NSString *)friendlyTitleForTool:(NSString *)tool state:(NSDictionary *)state {
    if ([state isKindOfClass:[NSDictionary class]]) {
        id title = state[@"title"];
        if ([title isKindOfClass:[NSString class]] && ((NSString *)title).length) return title;
        id metadata = state[@"metadata"];
        if ([metadata isKindOfClass:[NSDictionary class]] && [metadata[@"title"] isKindOfClass:[NSString class]] && ((NSString *)metadata[@"title"]).length)
            return metadata[@"title"];
    }
    static NSDictionary *names = nil;
    if (!names) names = @{
        @"shell": @"Shell", @"bash": @"Shell", @"read": @"Read", @"write": @"Write",
        @"edit": @"Edit", @"apply_patch": @"Edit", @"patch": @"Edit",
        @"glob": @"Find files", @"grep": @"Search", @"list": @"List files",
        @"webfetch": @"Fetch page", @"websearch": @"Web search", @"codesearch": @"Code search",
        @"task": @"Subagent", @"subagent": @"Subagent", @"question": @"Question",
        @"todowrite": @"Todos", @"todoread": @"Todos", @"skill": @"Skill",
        @"lsp": @"Code intelligence", @"batch": @"Batch", @"execute": @"Execute",
        @"invalid": @"Tool",
    };
    NSString *friendly = names[tool.lowercaseString ?: @""];
    if (friendly) return friendly;
    // MCP tools arrive as server_tool; show the tool part.
    NSString *base = tool ?: @"";
    NSRange underscore = [base rangeOfString:@"_" options:NSBackwardsSearch];
    if (underscore.location != NSNotFound && underscore.location + 1 < base.length)
        base = [base substringFromIndex:underscore.location + 1];
    base = [[base stringByReplacingOccurrencesOfString:@"_" withString:@" "]
            stringByReplacingOccurrencesOfString:@"-" withString:@" "];
    if (!base.length) return @"Tool";
    return [[[base substringToIndex:1] uppercaseString] stringByAppendingString:[base substringFromIndex:1]];
}

// The one-line summary under a tool title: the command, path,
// query, or question the call is actually about. Covers the
// known input shapes first, then nested ones (question's
// questions[], todowrite's todos[]), then a streaming state's
// raw JSON input.
+ (NSString *)detailFromToolInput:(id)input tool:(NSString *)tool {
    if ([input isKindOfClass:[NSString class]]) {
        NSString *raw = input;
        for (NSString *key in @[@"command", @"filePath", @"path", @"pattern", @"query", @"url", @"description"]) {
            NSRange r = [raw rangeOfString:[NSString stringWithFormat:@"\"%@\"", key]];
            if (r.location == NSNotFound) continue;
            NSString *rest = [raw substringFromIndex:NSMaxRange(r)];
            NSRange colon = [rest rangeOfString:@":"];
            if (colon.location == NSNotFound) continue;
            rest = [[rest substringFromIndex:NSMaxRange(colon)] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            if (![rest hasPrefix:@"\""]) continue;
            rest = [rest substringFromIndex:1];
            NSRange end = [rest rangeOfString:@"\""];
            if (end.location == NSNotFound) continue;
            NSString *value = [rest substringToIndex:end.location];
            if (value.length) return value;
        }
        return @"";
    }
    if (![input isKindOfClass:[NSDictionary class]]) return @"";
    NSDictionary *dict = input;
    if ([tool isEqualToString:@"question"]) {
        id questions = dict[@"questions"];
        if ([questions isKindOfClass:[NSArray class]] && ((NSArray *)questions).count &&
            [((NSArray *)questions)[0] isKindOfClass:[NSDictionary class]]) {
            id q = ((NSArray *)questions)[0][@"question"] ?: ((NSArray *)questions)[0][@"header"];
            if ([q isKindOfClass:[NSString class]] && ((NSString *)q).length) return q;
        }
    }
    for (NSString *key in @[@"command", @"description", @"filePath", @"path", @"pattern", @"query", @"url",
                            @"prompt", @"name", @"title", @"question", @"header", @"file", @"directory", @"cwd"]) {
        id value = dict[key];
        if ([value isKindOfClass:[NSString class]] && ((NSString *)value).length) return value;
    }
    for (NSString *key in dict.allKeys) {
        id value = dict[key];
        if (![value isKindOfClass:[NSArray class]] || !((NSArray *)value).count) continue;
        id first = ((NSArray *)value)[0];
        if ([first isKindOfClass:[NSDictionary class]]) {
            for (NSString *inner in @[@"question", @"header", @"content", @"title", @"name", @"path", @"filePath", @"command", @"text"]) {
                id iv = first[inner];
                if ([iv isKindOfClass:[NSString class]] && ((NSString *)iv).length) return iv;
            }
        } else if ([first isKindOfClass:[NSString class]] && ((NSString *)first).length) {
            return first;
        }
    }
    return @"";
}

+ (NSString *)durationTextFromMilliseconds:(long long)ms {
    if (ms <= 0) return @"";
    long seconds = (long)(ms / 1000);
    if (seconds < 1) return @"<1s";
    if (seconds < 60) return [NSString stringWithFormat:@"%lds", seconds];
    return [NSString stringWithFormat:@"%ldm %lds", seconds / 60, seconds % 60];
}

+ (NSArray *)displayItemsFromMessages:(NSArray *)messages {
    // Real server shape (opencode 2.3.0, pinned a6b15d33):
    // user:      {type:"user", text:"...", time:{created}}
    // assistant: {type:"assistant", model:{id, providerID}, time:{created, completed},
    //            content:[{type:"text", text:"..."},
    //            {type:"reasoning", text:"..."},
    //            {type:"tool", name:"shell", state:{status, input:{command},
    //             content:[{type:"text", text:"..."}]}}]}
    // shell:     {type:"shell", command, status, exit, output}
    // idle:      {type:"idle", outcome:"succeeded"} (skipped, it is a status line)
    // ToolState statuses are streaming|running|completed|error. There
    // is no state.output in 2.3.0: completed/error output lives in
    // state.content, and a streaming state's input is a plain string.
    NSMutableArray *items = [NSMutableArray array];
    NSInteger messageIndex = 0;
    for (id raw in messages) {
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *message = raw;
        NSString *role = message[@"type"];
        if (![role isKindOfClass:[NSString class]]) role = @"assistant";
        if ([role isEqualToString:@"idle"]) continue;
        NSString *messageID = message[@"id"];
        if (![messageID isKindOfClass:[NSString class]]) messageID = [NSString stringWithFormat:@"m%ld", (long)messageIndex];
        NSString *modelID = @"";
        NSString *providerID = @"";
        id model = message[@"model"];
        if ([model isKindOfClass:[NSDictionary class]]) {
            if ([model[@"id"] isKindOfClass:[NSString class]]) modelID = model[@"id"];
            if ([model[@"providerID"] isKindOfClass:[NSString class]]) providerID = model[@"providerID"];
        }
        NSString *duration = @"";
        NSDictionary *time = message[@"time"];
        if ([time isKindOfClass:[NSDictionary class]]) {
            NSNumber *created = time[@"created"];
            NSNumber *completed = time[@"completed"];
            if ([created isKindOfClass:[NSNumber class]] && [completed isKindOfClass:[NSNumber class]] && completed.longLongValue > created.longLongValue) {
                long seconds = (completed.longLongValue - created.longLongValue) / 1000;
                duration = seconds < 60 ? [NSString stringWithFormat:@"%lds", seconds] : [NSString stringWithFormat:@"%ldm %lds", seconds / 60, seconds % 60];
            }
        }
        NSString *sentTime = @"";
        if ([time isKindOfClass:[NSDictionary class]] && [time[@"created"] isKindOfClass:[NSNumber class]]) {
            NSDate *date = [NSDate dateWithTimeIntervalSince1970:((NSNumber *)time[@"created"]).doubleValue / 1000.0];
            NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
            formatter.timeStyle = NSDateFormatterShortStyle;
            formatter.dateStyle = NSDateFormatterNoStyle;
            sentTime = [formatter stringFromDate:date];
        }
        NSArray *parts = message[@"content"];
        if ([role isEqualToString:@"shell"]) {
            // 2.3.0 top-level shell message: {type:"shell", command,
            // status, exit, output}. It has no content[] and no text,
            // so without this it would be dropped silently. Render
            // it as a shell tool row.
            NSString *command = message[@"command"];
            if (![command isKindOfClass:[NSString class]]) command = @"";
            NSString *shellStatus = message[@"status"];
            if (![shellStatus isKindOfClass:[NSString class]]) shellStatus = @"";
            // Map shell statuses onto tool states: exited clean
            // is completed; a nonzero exit, timeout, or kill is
            // an error, not a green check.
            NSNumber *exitCode = message[@"exit"];
            NSString *mappedStatus = shellStatus;
            if ([shellStatus isEqualToString:@"exited"])
                mappedStatus = ([exitCode isKindOfClass:[NSNumber class]] && exitCode.longLongValue != 0) ? @"error" : @"completed";
            else if ([shellStatus isEqualToString:@"timeout"] || [shellStatus isEqualToString:@"killed"])
                mappedStatus = @"error";
            NSString *shellOutput = message[@"output"];
            if (![shellOutput isKindOfClass:[NSString class]]) shellOutput = @"";
            if (shellOutput.length > 65536) shellOutput = [shellOutput substringFromIndex:shellOutput.length - 65536];
            [items addObject:@{@"kind": @"tool", @"role": role, @"text": @"Shell", @"toolName": @"shell", @"detail": command, @"output": shellOutput, @"state": mappedStatus, @"model": modelID, @"provider": providerID, @"duration": duration, @"sentTime": sentTime, @"key": messageID}];
            messageIndex++;
            continue;
        }
        if (![parts isKindOfClass:[NSArray class]] || !parts.count) {
            NSString *text = message[@"text"];
            // A compaction message carries its summary instead of text.
            if (![text isKindOfClass:[NSString class]] && [role isEqualToString:@"compaction"]) text = message[@"summary"];
            if ([text isKindOfClass:[NSString class]] && text.length)
                [items addObject:@{@"kind": @"text", @"role": role, @"text": text, @"detail": @"", @"output": @"", @"model": modelID, @"provider": providerID, @"duration": duration, @"sentTime": sentTime, @"key": [NSString stringWithFormat:@"%@:0", messageID]}];
            messageIndex++;
            continue;
        }
        NSInteger partIndex = 0;
        for (id partRaw in parts) {
            if (![partRaw isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *part = partRaw;
            NSString *type = part[@"type"];
            NSString *key = [NSString stringWithFormat:@"%@:%ld", messageID, (long)partIndex];
            if ([type isEqualToString:@"text"] && [part[@"text"] isKindOfClass:[NSString class]] && ((NSString *)part[@"text"]).length) {
                [items addObject:@{@"kind": @"text", @"role": role, @"text": part[@"text"], @"detail": @"", @"output": @"", @"model": modelID, @"provider": providerID, @"duration": duration, @"sentTime": sentTime, @"key": key}];
            } else if ([type isEqualToString:@"tool"]) {
                NSString *tool = part[@"name"];
                if (![tool isKindOfClass:[NSString class]]) tool = @"tool";
                NSDictionary *state = part[@"state"];
                NSString *status = @"";
                NSString *detail = @"";
                NSString *output = @"";
                if ([state isKindOfClass:[NSDictionary class]]) {
                    if ([state[@"status"] isKindOfClass:[NSString class]]) status = state[@"status"];
                    detail = [OCChatViewController detailFromToolInput:state[@"input"] tool:tool];
                    // 2.3.0 has no state.output: completed/error
                    // output is state.content (see textFromToolContent).
                    output = [OCChatViewController textFromToolContent:state[@"content"]];
                    if (!output.length) {
                        // A running shell streams its partial output
                        // through state.metadata; without this a
                        // running command shows nothing until it ends.
                        id metadata = state[@"metadata"];
                        if ([metadata isKindOfClass:[NSDictionary class]] && [metadata[@"output"] isKindOfClass:[NSString class]])
                            output = metadata[@"output"];
                    }
                    if (!output.length) {
                        id out = state[@"output"]; // pre-2.3.0 shape, kept as a fallback
                        if ([out isKindOfClass:[NSString class]]) output = out;
                        else if ([out isKindOfClass:[NSDictionary class]] || [out isKindOfClass:[NSArray class]]) {
                            NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
                            if (json) output = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] ?: @"";
                        }
                    }
                    if (!output.length) {
                        // An error state's message, when it has no content.
                        id err = state[@"error"];
                        if ([err isKindOfClass:[NSDictionary class]] && [err[@"message"] isKindOfClass:[NSString class]]) output = err[@"message"];
                    }
                }
                // OpenCode keeps only the last 64 KiB of shell output.
                if (output.length > 65536) output = [output substringFromIndex:output.length - 65536];
                // The part's own clock: created -> ran -> completed.
                // Duration and the live elapsed counter come from
                // here, not from the whole message.
                NSString *toolDuration = @"";
                NSNumber *startedAt = @0;
                NSDictionary *partTime = part[@"time"];
                if ([partTime isKindOfClass:[NSDictionary class]]) {
                    NSNumber *ran = partTime[@"ran"];
                    NSNumber *created = partTime[@"created"];
                    NSNumber *completed = partTime[@"completed"];
                    if ([ran isKindOfClass:[NSNumber class]]) startedAt = ran;
                    else if ([created isKindOfClass:[NSNumber class]]) startedAt = created;
                    if ([completed isKindOfClass:[NSNumber class]] && startedAt.longLongValue > 0)
                        toolDuration = [OCChatViewController durationTextFromMilliseconds:completed.longLongValue - startedAt.longLongValue];
                }
                NSString *title = [OCChatViewController friendlyTitleForTool:tool state:state];
                [items addObject:@{@"kind": @"tool", @"role": role, @"text": title, @"toolName": tool, @"detail": detail, @"output": output, @"state": status, @"model": modelID, @"provider": providerID, @"duration": toolDuration, @"startedAt": startedAt, @"sentTime": sentTime, @"key": key}];
            } else if ([type isEqualToString:@"reasoning"]) {
                NSString *reasoningText = [part[@"text"] isKindOfClass:[NSString class]] ? part[@"text"] : @"";
                // The part's clock says whether thinking is still
                // streaming or done, and how long it took.
                NSString *reasoningState = @"streaming";
                NSString *reasoningDuration = @"";
                NSDictionary *partTime = part[@"time"];
                if ([partTime isKindOfClass:[NSDictionary class]]) {
                    NSNumber *created = partTime[@"created"];
                    NSNumber *completed = partTime[@"completed"];
                    if ([completed isKindOfClass:[NSNumber class]]) {
                        reasoningState = @"completed";
                        if ([created isKindOfClass:[NSNumber class]])
                            reasoningDuration = [OCChatViewController durationTextFromMilliseconds:completed.longLongValue - created.longLongValue];
                    }
                }
                [items addObject:@{@"kind": @"reasoning", @"role": @"reasoning", @"text": reasoningText, @"detail": @"", @"output": @"", @"state": reasoningState, @"model": modelID, @"provider": providerID, @"duration": reasoningDuration, @"sentTime": sentTime, @"key": key}];
            }
            partIndex++;
        }
        messageIndex++;
    }
    return items;
}

// Pending forms (the question tool) become display items too
// (kind "form"), appended after the messages: the agent is
// blocked on the answer, so the question renders as an inline
// card the user answers in place, like a permission request.
+ (NSArray *)formItemsFromForms:(NSArray *)forms {
    NSMutableArray *items = [NSMutableArray array];
    for (id raw in forms ?: @[]) {
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *form = raw;
        NSString *formID = form[@"id"];
        if (![formID isKindOfClass:[NSString class]]) continue;
        NSString *title = form[@"title"];
        if (![title isKindOfClass:[NSString class]] || !title.length) title = @"Question";
        NSArray *fields = [form[@"fields"] isKindOfClass:[NSArray class]] ? form[@"fields"] : @[];
        [items addObject:@{@"kind": @"form", @"role": @"form", @"text": title, @"detail": @"", @"output": @"", @"state": @"", @"model": @"", @"provider": @"", @"duration": @"", @"sentTime": @"", @"key": [@"form:" stringByAppendingString:formID], @"requestID": formID, @"fields": fields}];
    }
    return items;
}

// Permission requests become display items too (kind "permission"),
// appended after the messages: t3code shows them as an inline
// Approval card in the thread, not a modal alert.
+ (NSArray *)permissionItemsFromRequests:(NSArray *)requests {
    NSMutableArray *items = [NSMutableArray array];
    for (id raw in requests ?: @[]) {
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *req = raw;
        NSString *requestID = req[@"id"];
        if (![requestID isKindOfClass:[NSString class]]) continue;
        NSString *action = req[@"action"];
        if (![action isKindOfClass:[NSString class]] || !action.length) action = @"run this";
        NSString *message = req[@"message"];
        if (![message isKindOfClass:[NSString class]] || !message.length) {
            NSArray *resources = req[@"resources"];
            message = ([resources isKindOfClass:[NSArray class]] && resources.count && [resources[0] isKindOfClass:[NSString class]]) ? resources[0] : @"The agent wants to do this.";
        }
        [items addObject:@{@"kind": @"permission", @"role": @"permission", @"text": action, @"detail": message, @"output": @"", @"state": @"", @"model": @"", @"provider": @"", @"duration": @"", @"sentTime": @"", @"key": [@"permission:" stringByAppendingString:requestID], @"requestID": requestID}];
    }
    return items;
}

- (void)reloadMessages {
    __weak typeof(self) weakSelf = self;
    // Only stick to the bottom if the user is already there: the
    // 2-second poll used to yank the thread back down on every
    // refresh while the user was reading an earlier message.
    BOOL wasNearBottom = [self isNearBottom];
    [[self serverClient] fetchMessagesForSession:self.sessionID completion:^(NSArray *messages, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error || !messages) {
            // A failed refresh is a normal state (engine down).
            // Keep the messages already on screen; the empty
            // thread explains itself instead of going blank.
            strongSelf.loadError = YES;
            [strongSelf updateEmptyState];
            return;
        }
        strongSelf.loadError = NO;
        // The server returns messages newest first; the thread reads oldest first.
        strongSelf.lastMessages = messages;
        [strongSelf rebuildDisplayItemsPreservingScroll:wasNearBottom];
    }];
    [self checkPermissions];
    [self checkForms];
}

// One rebuild from the last fetched messages plus the current
// pending permissions. Both reloadMessages and checkPermissions
// funnel here, so neither calls the other.
- (void)rebuildDisplayItemsPreservingScroll:(BOOL)wasNearBottom {
    NSArray *chronological = [[(self.lastMessages ?: @[]) reverseObjectEnumerator] allObjects];
    NSMutableArray *items = [[OCChatViewController displayItemsFromMessages:chronological] mutableCopy];
    [items addObjectsFromArray:[OCChatViewController permissionItemsFromRequests:self.pendingPermissions]];
    [items addObjectsFromArray:[OCChatViewController formItemsFromForms:self.pendingForms]];
    self.displayItems = items;
    // While the user types in a question form, a reload would
    // rebuild the cell and drop the keyboard mid-answer; the
    // items still refresh, and the table catches up when
    // editing ends.
    if (!self.formEditing) [self.tableView reloadData];
    [self updateEmptyState];
    [self updatePills];
    if (wasNearBottom) [self scrollToBottom];
}

- (void)checkPermissions {
    __weak typeof(self) weakSelf = self;
    [[self serverClient] fetchPermissionsForSession:self.sessionID completion:^(NSArray *requests, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || error) return;
        // Replace, don't accumulate: the server lists what is still
        // pending, so a replied request drops out on its own.
        // Rebuild only when the pending set changed, or every
        // poll would reload the table while the user reads it.
        NSArray *oldIDs = [strongSelf.pendingPermissions valueForKey:@"id"];
        NSArray *newIDs = [(requests ?: @[]) valueForKey:@"id"];
        if ([oldIDs isEqualToArray:newIDs]) return;
        strongSelf.pendingPermissions = requests ?: @[];
        [strongSelf rebuildDisplayItemsPreservingScroll:[strongSelf isNearBottom]];
    }];
}

// Pending question forms, same replace-don't-accumulate rule
// as permissions: the server lists what is still unanswered.
- (void)checkForms {
    __weak typeof(self) weakSelf = self;
    [[self serverClient] fetchFormsForSession:self.sessionID completion:^(NSArray *forms, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || error) return;
        NSArray *oldIDs = [strongSelf.pendingForms valueForKey:@"id"];
        NSArray *newIDs = [(forms ?: @[]) valueForKey:@"id"];
        if ([oldIDs isEqualToArray:newIDs]) return;
        strongSelf.pendingForms = forms ?: @[];
        [strongSelf rebuildDisplayItemsPreservingScroll:[strongSelf isNearBottom]];
    }];
}

- (BOOL)isNearBottom {
    if (!self.tableView.contentSize.height) return YES;
    CGFloat bottom = self.tableView.contentOffset.y + self.tableView.bounds.size.height;
    return (self.tableView.contentSize.height - bottom) < 120;
}

- (void)updateEmptyState {
    if (self.displayItems.count) {
        self.tableView.backgroundView = nil;
        return;
    }
    UIView *wrap = [[UIView alloc] initWithFrame:self.tableView.bounds];
    wrap.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = self.loadError ? @"Could not load this chat." : @"How can I help?";
    titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
    titleLabel.textColor = [OCTheme textStrong];
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:titleLabel];
    UILabel *subLabel = [[UILabel alloc] init];
    subLabel.text = self.loadError ? @"Start the engine, then tap here to retry." : @"Ask anything — the agent runs on this device.";
    subLabel.font = [UIFont systemFontOfSize:15];
    subLabel.textColor = [OCTheme textBase];
    subLabel.textAlignment = NSTextAlignmentCenter;
    subLabel.numberOfLines = 0;
    subLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:subLabel];
    [NSLayoutConstraint activateConstraints:@[
        [titleLabel.centerXAnchor constraintEqualToAnchor:wrap.centerXAnchor],
        [titleLabel.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor constant:-12],
        [titleLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:wrap.leadingAnchor constant:32],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:wrap.trailingAnchor constant:-32],
        [subLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:8],
        [subLabel.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:32],
        [subLabel.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-32],
    ]];
    if (self.loadError) {
        wrap.userInteractionEnabled = YES;
        UITapGestureRecognizer *retryTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(retryLoadTapped)];
        [wrap addGestureRecognizer:retryTap];
    }
    self.tableView.backgroundView = wrap;
}

- (void)retryLoadTapped {
    [self reloadMessages];
}

- (void)scrollToBottom {
    NSInteger rows = [self.tableView numberOfRowsInSection:0];
    if (!rows) return;
    NSIndexPath *last = [NSIndexPath indexPathForRow:rows - 1 inSection:0];
    [self.tableView scrollToRowAtIndexPath:last atScrollPosition:UITableViewScrollPositionBottom animated:YES];
}

// Three dots pulsing in sequence — the smooth, continuous
// loading motion shared by the working row and running tool
// rows. Core Animation drives it, so it never steps or stalls
// while the thread reloads around it.
- (UIView *)pulsingDotsViewWithDotSize:(CGFloat)dotSize spacing:(CGFloat)spacing {
    UIView *dots = [[UIView alloc] init];
    dots.translatesAutoresizingMaskIntoConstraints = NO;
    [dots.widthAnchor constraintEqualToConstant:dotSize * 3 + spacing * 2].active = YES;
    [dots.heightAnchor constraintEqualToConstant:dotSize].active = YES;
    for (NSInteger i = 0; i < 3; i++) {
        UIView *dot = [[UIView alloc] init];
        dot.backgroundColor = [OCTheme interactive];
        dot.layer.cornerRadius = dotSize / 2;
        dot.translatesAutoresizingMaskIntoConstraints = NO;
        [dots addSubview:dot];
        [NSLayoutConstraint activateConstraints:@[
            [dot.leadingAnchor constraintEqualToAnchor:dots.leadingAnchor constant:i * (dotSize + spacing)],
            [dot.centerYAnchor constraintEqualToAnchor:dots.centerYAnchor],
            [dot.widthAnchor constraintEqualToConstant:dotSize],
            [dot.heightAnchor constraintEqualToConstant:dotSize],
        ]];
        if (UIAccessibilityIsReduceMotionEnabled()) {
            dot.alpha = 0.8;
            continue;
        }
        CFTimeInterval begin = CACurrentMediaTime() + i * 0.18;
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0.25;
        fade.toValue = @1.0;
        fade.duration = 0.55;
        fade.autoreverses = YES;
        fade.repeatCount = HUGE_VALF;
        fade.beginTime = begin;
        fade.fillMode = kCAFillModeBackwards;
        fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        fade.removedOnCompletion = NO;
        [dot.layer addAnimation:fade forKey:@"ocDotFade"];
        CABasicAnimation *grow = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        grow.fromValue = @0.75;
        grow.toValue = @1.15;
        grow.duration = 0.55;
        grow.autoreverses = YES;
        grow.repeatCount = HUGE_VALF;
        grow.beginTime = begin;
        grow.fillMode = kCAFillModeBackwards;
        grow.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        grow.removedOnCompletion = NO;
        [dot.layer addAnimation:grow forKey:@"ocDotGrow"];
    }
    return dots;
}

// While the agent is working, a footer row at the bottom of the
// thread shows the app mark with a "Working" label and pulsing
// dots, in the style of a chat app's working indicator: the
// mark breathes inside a soft expanding ring, so the wait reads
// as alive from the moment the prompt is sent until the first
// token or tool row arrives. It is the thread's table footer,
// so it sits under the last message and scrolls with it.
- (void)updateActivityFooter {
    if (!self.waitingForReply) {
        self.tableView.tableFooterView = nil;
        return;
    }
    UIView *footer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 52)];

    UIView *markWrap = [[UIView alloc] init];
    markWrap.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:markWrap];

    UIView *ring = [[UIView alloc] init];
    ring.layer.cornerRadius = 16;
    ring.layer.borderWidth = 1.5;
    ring.layer.borderColor = [[OCTheme interactive] colorWithAlphaComponent:0.55].CGColor;
    ring.translatesAutoresizingMaskIntoConstraints = NO;
    [markWrap addSubview:ring];
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    if (reduceMotion) ring.alpha = 0.35;
    CABasicAnimation *ringGrow = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    ringGrow.fromValue = @1.0;
    ringGrow.toValue = @1.28;
    ringGrow.duration = 1.6;
    ringGrow.repeatCount = HUGE_VALF;
    ringGrow.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    ringGrow.removedOnCompletion = NO;
    if (!reduceMotion) [ring.layer addAnimation:ringGrow forKey:@"ocRingGrow"];
    CABasicAnimation *ringFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    ringFade.fromValue = @0.55;
    ringFade.toValue = @0.0;
    ringFade.duration = 1.6;
    ringFade.repeatCount = HUGE_VALF;
    ringFade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    ringFade.removedOnCompletion = NO;
    if (!reduceMotion) [ring.layer addAnimation:ringFade forKey:@"ocRingFade"];

    UIImageView *mark = [[UIImageView alloc] init];
    NSString *logoPath = [[NSBundle mainBundle] pathForResource:@"OpenCodeLogo" ofType:@"png"];
    mark.image = logoPath ? [UIImage imageWithContentsOfFile:logoPath] : [UIImage imageNamed:@"OpenCodeLogo"];
    mark.contentMode = UIViewContentModeScaleAspectFill;
    mark.layer.cornerRadius = 14;
    mark.clipsToBounds = YES;
    mark.translatesAutoresizingMaskIntoConstraints = NO;
    [markWrap addSubview:mark];
    CABasicAnimation *breathe = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    breathe.fromValue = @1.0;
    breathe.toValue = @1.07;
    breathe.duration = 0.9;
    breathe.autoreverses = YES;
    breathe.repeatCount = HUGE_VALF;
    breathe.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    breathe.removedOnCompletion = NO;
    if (!reduceMotion) [mark.layer addAnimation:breathe forKey:@"ocMarkBreathe"];

    UILabel *label = [[UILabel alloc] init];
    label.text = @"Working";
    label.font = [OCTheme scaledFontOfSize:15 weight:UIFontWeightSemibold];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = [OCTheme textStrong];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [footer addSubview:label];

    UIView *dots = [self pulsingDotsViewWithDotSize:5 spacing:4];
    [footer addSubview:dots];

    [NSLayoutConstraint activateConstraints:@[
        [markWrap.leadingAnchor constraintEqualToAnchor:footer.leadingAnchor constant:16],
        [markWrap.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
        [markWrap.widthAnchor constraintEqualToConstant:32],
        [markWrap.heightAnchor constraintEqualToConstant:32],
        [ring.centerXAnchor constraintEqualToAnchor:markWrap.centerXAnchor],
        [ring.centerYAnchor constraintEqualToAnchor:markWrap.centerYAnchor],
        [ring.widthAnchor constraintEqualToConstant:32],
        [ring.heightAnchor constraintEqualToConstant:32],
        [mark.centerXAnchor constraintEqualToAnchor:markWrap.centerXAnchor],
        [mark.centerYAnchor constraintEqualToAnchor:markWrap.centerYAnchor],
        [mark.widthAnchor constraintEqualToConstant:28],
        [mark.heightAnchor constraintEqualToConstant:28],
        [label.leadingAnchor constraintEqualToAnchor:markWrap.trailingAnchor constant:10],
        [label.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
        [dots.leadingAnchor constraintEqualToAnchor:label.trailingAnchor constant:6],
        [dots.centerYAnchor constraintEqualToAnchor:footer.centerYAnchor],
    ]];
    self.tableView.tableFooterView = footer;
}

- (void)startPolling {
    [self.pollTimer invalidate];
    self.waitingForReply = YES;
    [self updateSendButton];
    [self updateActivityFooter];
    __weak typeof(self) weakSelf = self;
    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        [weakSelf reloadMessages];
        [weakSelf checkSessionIdle];
    }];
}

- (void)stopPolling {
    [self.pollTimer invalidate];
    self.pollTimer = nil;
    self.waitingForReply = NO;
    [self updateSendButton];
    [self updateActivityFooter];
    [self refreshPills];
}

// The server marks a session idle when the agent finishes (time.idle >=
// time.busy). Stop polling then, so the thread does not refetch forever.
- (void)checkSessionIdle {
    if (!self.waitingForReply) return;
    [[self serverClient] fetchSession:self.sessionID completion:^(NSDictionary *session, NSError *error) {
        if (error || !session) return;
        NSDictionary *time = session[@"time"];
        if (![time isKindOfClass:[NSDictionary class]]) return;
        NSNumber *busy = time[@"busy"];
        NSNumber *idle = time[@"idle"];
        if ([busy isKindOfClass:[NSNumber class]] && [idle isKindOfClass:[NSNumber class]] &&
            idle.longLongValue > 0 && idle.longLongValue >= busy.longLongValue) {
            [self stopPolling];
            [self reloadMessages];
        }
    }];
}

#pragma mark - Send / stop

- (void)sendPromptText:(NSString *)text {
    [self sendPromptText:text files:nil];
}

- (void)sendPromptText:(NSString *)text files:(nullable NSArray *)files {
    if (!text.length || self.waitingForReply) return;
    [self startPolling];
    [[self serverClient] sendPrompt:text files:files.count ? files : nil toSession:self.sessionID completion:^(NSDictionary *message, NSError *error) {
        (void)message;
        if (error) {
            [self stopPolling];
            [self showError:error];
            return;
        }
        if (files.count) {
            [self.pendingAttachments removeObjectsInArray:files];
            [self updateAttachmentsStrip];
        }
        [self reloadMessages];
    }];
}

- (void)sendTapped {
    // The circular send button: while a reply is in flight it
    // stops, with text it sends. Empty, the button is dimmed
    // and disabled (see updateSendButton), so this does not
    // fire; the empty check stays as a guard.
    if (self.waitingForReply) { [self stopTapped]; return; }
    NSString *text = [self.composer.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) { [self.composer becomeFirstResponder]; return; }
    NSArray *files = [self.pendingAttachments copy];
    self.composer.text = @"";
    [self textViewDidChange:self.composer];
    [self.composer resignFirstResponder];
    [self sendPromptText:text files:files];
}

- (void)stopTapped {
    [[self serverClient] interruptSession:self.sessionID completion:^(NSError *error) {
        (void)error;
        [self stopPolling];
        [self reloadMessages];
    }];
}

- (void)showError:(NSError *)error {
    // Inline, not modal: a short reason at the top of the thread
    // that fades away on its own. A failed send or model pick is a
    // normal state (the engine is not running), not something to
    // block the whole screen with an OK button for.
    NSString *message = error.localizedDescription ?: @"Something went wrong.";
    dispatch_async(dispatch_get_main_queue(), ^{
        self.errorBannerLabel.text = message;
        BOOL wasHidden = self.errorBanner.hidden;
        self.errorBanner.hidden = NO;
        if (wasHidden && !UIAccessibilityIsReduceMotionEnabled()) {
            self.errorBanner.alpha = 0;
            self.errorBanner.transform = CGAffineTransformMakeTranslation(0, -6);
            [UIView animateWithDuration:0.25 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
                self.errorBanner.alpha = 1;
                self.errorBanner.transform = CGAffineTransformIdentity;
            } completion:nil];
        }
        self.errorBannerToken++;
        NSInteger token = self.errorBannerToken;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (token == self.errorBannerToken) {
                [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
                    self.errorBanner.alpha = 0;
                } completion:^(BOOL finished) {
                    (void)finished;
                    if (token == self.errorBannerToken) {
                        self.errorBanner.hidden = YES;
                        self.errorBanner.alpha = 1;
                    }
                }];
            }
        });
    });
}

#pragma mark - Model picker

// The model picker: a compact Liquid Glass card above the
// composer, models only — no Agent section, the agent stays the
// server default. Rows are the model name only, the selected
// one checkmarked, with no provider heading and no scroll line.
// The chip shows the model only.
- (void)pickModel {
    OCModelPickerViewController *picker = [[OCModelPickerViewController alloc] initWithSessionID:self.sessionID
                                                                                   currentModelID:self.currentModelID
                                                                                 currentProviderID:self.currentProviderID];
    __weak typeof(self) weakSelf = self;
    picker.selectionChanged = ^(NSString *modelID, NSString *providerID, NSString *modelName) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.currentModelID = modelID;
        strongSelf.currentProviderID = providerID;
        strongSelf.currentModelName = modelName;
        [strongSelf.modelChipButton setTitle:[strongSelf modelChipTitle] forState:UIControlStateNormal];
    };
    picker.dismissHandler = ^{
        [weakSelf dismissViewControllerAnimated:YES completion:nil];
    };
    // A compact glass card above the composer, like the + attach
    // card — not a full-screen sheet. Slightly wider than the +
    // card (0.85 vs 0.7) so model names fit; its bottom sits
    // 8 pt above the composer, height capped by the card, models
    // scrolling inside.
    [self.view layoutIfNeeded];
    OCGlassCardViewController *card = [[OCGlassCardViewController alloc] initWithContentViewController:picker
                                                                                         widthFraction:0.85
                                                                                            anchorView:self.composerPill
                                                                                         anchorSpacing:8];
    [self presentViewController:card animated:YES completion:nil];
}

#pragma mark - Attach

// The + button's attach card: a glass card, ~70% wide, its bottom
// 8 pt above the composer pill. The card picks the action; the
// pickers run from here once the card is dismissed.
- (void)attachButtonTapped {
    OCAttachCardViewController *attach = [[OCAttachCardViewController alloc] init];
    __weak typeof(self) weakSelf = self;
    attach.selectionHandler = ^(NSString *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf dismissViewControllerAnimated:YES completion:^{
            [strongSelf handleAttachAction:action];
        }];
    };
    [self.view layoutIfNeeded];
    OCGlassCardViewController *card = [[OCGlassCardViewController alloc] initWithContentViewController:attach
                                                                                         widthFraction:0.7
                                                                                            anchorView:self.composerPill
                                                                                         anchorSpacing:8];
    [self presentViewController:card animated:YES completion:nil];
}

- (void)handleAttachAction:(NSString *)action {
    if ([action isEqualToString:@"Camera"]) {
        [self presentCameraPicker];
    } else if ([action isEqualToString:@"Photo or Video"]) {
        [self presentPhotoPicker];
    } else if ([action isEqualToString:@"Files"]) {
        [self presentDocumentPicker];
    } else if ([action isEqualToString:@"Project file"]) {
        [self presentProjectFilePicker];
    } else if ([action isEqualToString:@"Paste"]) {
        [self pasteIntoComposer];
    }
}

// Phone-local files are uploaded to the guest first, then
// referenced as file:// URIs; guest project files need no upload.
- (void)uploadAttachmentData:(NSData *)data name:(NSString *)name {
    if (!data.length) return;
    NSString *safeName = [name stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    if (!safeName.length) safeName = @"file";
    NSString *guestPath = [@"/tmp/attachments" stringByAppendingPathComponent:safeName];
    __weak typeof(self) weakSelf = self;
    [[self serverClient] writeFileAtPath:guestPath content:data completion:^(NSString *resolvedPath, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error || !resolvedPath.length) {
            [strongSelf showError:error ?: [NSError errorWithDomain:@"OC" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"Could not attach that file"}]];
            return;
        }
        [strongSelf addPendingAttachmentWithURI:[@"file://" stringByAppendingString:resolvedPath] name:name];
    }];
}

- (void)presentCameraPicker {
    if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypeCamera]) {
        [self showError:[NSError errorWithDomain:@"OC" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"Camera is not available on this device"}]];
        return;
    }
    UIImagePickerController *picker = [[UIImagePickerController alloc] init];
    picker.sourceType = UIImagePickerControllerSourceTypeCamera;
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)imagePickerController:(UIImagePickerController *)picker didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info {
    UIImage *image = info[UIImagePickerControllerOriginalImage];
    [picker dismissViewControllerAnimated:YES completion:nil];
    if (!image) return;
    NSData *jpeg = UIImageJPEGRepresentation(image, 0.85);
    if (!jpeg.length) return;
    NSString *name = [NSString stringWithFormat:@"IMG-%lld.jpg", (long long)[[NSDate date] timeIntervalSince1970]];
    [self uploadAttachmentData:jpeg name:name];
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)picker {
    [picker dismissViewControllerAnimated:YES completion:nil];
}

- (void)presentPhotoPicker {
    PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
    config.selectionLimit = 1;
    config.filter = [PHPickerFilter anyFilterMatchingSubfilters:@[[PHPickerFilter imagesFilter], [PHPickerFilter videosFilter]]];
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *result = results.firstObject;
    if (!result) return;
    NSItemProvider *provider = result.itemProvider;
    NSString *name = provider.suggestedName;
    if (![name isKindOfClass:[NSString class]] || !name.length) {
        name = [NSString stringWithFormat:@"photo-%lld", (long long)[[NSDate date] timeIntervalSince1970]];
    }
    if ([provider canLoadObjectOfClass:[UIImage class]]) {
        [provider loadObjectOfClass:[UIImage class] completionHandler:^(id<NSItemProviderReading> object, NSError *error) {
            if (error || ![object isKindOfClass:[UIImage class]]) return;
            NSData *jpeg = UIImageJPEGRepresentation((UIImage *)object, 0.85);
            if (!jpeg.length) return;
            NSString *fileName = name;
            if (!fileName.pathExtension.length) fileName = [fileName stringByAppendingPathExtension:@"jpg"];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self uploadAttachmentData:jpeg name:fileName];
            });
        }];
    } else if ([provider hasItemConformingToTypeIdentifier:UTTypeMovie.identifier]) {
        [provider loadFileRepresentationForTypeIdentifier:UTTypeMovie.identifier completionHandler:^(NSURL *url, NSError *error) {
            if (error || !url) return;
            NSData *data = [NSData dataWithContentsOfURL:url];
            if (!data.length) return;
            NSString *fileName = name;
            if (!fileName.pathExtension.length) fileName = [fileName stringByAppendingPathExtension:@"mov"];
            dispatch_async(dispatch_get_main_queue(), ^{
                [self uploadAttachmentData:data name:fileName];
            });
        }];
    }
}

- (void)presentDocumentPicker {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    NSURL *url = urls.firstObject;
    if (!url) return;
    BOOL access = [url startAccessingSecurityScopedResource];
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (access) [url stopAccessingSecurityScopedResource];
    if (!data.length) return;
    [self uploadAttachmentData:data name:url.lastPathComponent ?: @"file"];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
}

- (void)presentProjectFilePicker {
    OCFilesViewController *files = [[OCFilesViewController alloc] init];
    files.pickMode = YES;
    __weak typeof(self) weakSelf = self;
    files.selectionHandler = ^(NSString *guestPath) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.navigationController popToViewController:strongSelf animated:YES];
        [strongSelf addPendingAttachmentWithURI:[@"file://" stringByAppendingString:guestPath]
                                           name:guestPath.lastPathComponent ?: @"file"];
    };
    [self.navigationController pushViewController:files animated:YES];
}

- (void)pasteIntoComposer {
    NSString *text = [UIPasteboard generalPasteboard].string;
    if (!text.length) return;
    NSRange selected = self.composer.selectedRange;
    NSString *current = self.composer.text ?: @"";
    NSUInteger loc = MIN(selected.location, current.length);
    NSUInteger len = MIN(selected.length, current.length - loc);
    self.composer.text = [current stringByReplacingCharactersInRange:NSMakeRange(loc, len) withString:text];
    self.composer.selectedRange = NSMakeRange(loc + text.length, 0);
    [self textViewDidChange:self.composer];
    [self.composer becomeFirstResponder];
}

#pragma mark - Permissions

- (void)replyPermission:(NSString *)requestID decision:(NSString *)decision {
    // Drop the card at once: the server's list catches up on the
    // next poll, but the user should not have to wait to see their
    // answer land.
    NSMutableArray *remaining = [NSMutableArray array];
    for (NSDictionary *req in self.pendingPermissions) {
        if (![req[@"id"] isEqualToString:requestID]) [remaining addObject:req];
    }
    self.pendingPermissions = remaining;
    [self rebuildDisplayItemsPreservingScroll:[self isNearBottom]];
    [[self serverClient] replyPermission:requestID sessionID:self.sessionID decision:decision completion:^(NSError *error) {
        if (error) [self showError:error];
        [self reloadMessages];
    }];
}

#pragma mark - SSE events

- (void)serverClientDidReceiveEvent:(NSDictionary *)event {
    NSString *type = event[@"type"];
    if (![type isKindOfClass:[NSString class]]) return;
    if ([type isEqualToString:@"server.connected"]) return;
    // Any session/message/permission/tool/form event refreshes this thread.
    if ([type containsString:@"message"] || [type containsString:@"session"] ||
        [type containsString:@"permission"] || [type containsString:@"tool"] ||
        [type containsString:@"form"] || [type containsString:@"question"]) {
        [self reloadMessages];
    }
}

- (void)serverClientEventStreamDidFail:(NSError *)error {
    // The client auto-reconnects. Polling keeps the thread live meanwhile.
    if (self.waitingForReply && !self.pollTimer) [self startPolling];
}

#pragma mark - Table

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.displayItems.count;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:NO];
    NSDictionary *item = self.displayItems[indexPath.row];
    NSString *kind = item[@"kind"];
    NSString *key = item[@"key"];
    if (![key isKindOfClass:[NSString class]]) return;
    if ([kind isEqualToString:@"tool"] || [kind isEqualToString:@"reasoning"]) {
        if ([self.expandedKeys containsObject:key]) [self.expandedKeys removeObject:key];
        else [self.expandedKeys addObject:key];
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
    } else if ([kind isEqualToString:@"text"] && [item[@"role"] isEqualToString:@"user"]) {
        if ([self.expandedUserKeys containsObject:key]) [self.expandedUserKeys removeObject:key];
        else [self.expandedUserKeys addObject:key];
        [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellID = @"MessageCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:cellID];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = [UIColor clearColor];
    }
    // Cells are reused; clear the previous message's views first.
    for (UIView *v in cell.contentView.subviews) [v removeFromSuperview];

    NSDictionary *item = self.displayItems[indexPath.row];
    NSString *kind = item[@"kind"];
    NSString *role = item[@"role"];

    if ([kind isEqualToString:@"permission"]) {
        [self configurePermissionCell:cell item:item row:indexPath.row];
    } else if ([kind isEqualToString:@"form"]) {
        [self configureFormCell:cell item:item row:indexPath.row];
    } else if ([kind isEqualToString:@"tool"]) {
        [self configureToolCell:cell item:item];
    } else if ([kind isEqualToString:@"reasoning"]) {
        [self configureReasoningCell:cell item:item];
    } else if ([role isEqualToString:@"user"]) {
        [self configureUserCell:cell item:item];
    } else {
        [self configureAssistantCell:cell item:item];
    }
    return cell;
}

// User message, OpenCode Mobile's way: a right-aligned bubble
// in the raised surface with a border, 8px radius, at most 82%
// wide, plain text.
// A faint sent-time sits under the bubble. Past 12 lines it
// folds to the first 8 with a Read more toggle.
- (void)configureUserCell:(UITableViewCell *)cell item:(NSDictionary *)item {
    NSString *text = item[@"text"];
    NSString *key = item[@"key"];
    BOOL folded = NO;
    NSString *shownText = text;
    NSArray *lines = [text componentsSeparatedByString:@"\n"];
    if (lines.count > 12 && ![self.expandedUserKeys containsObject:key]) {
        folded = YES;
        shownText = [[lines subarrayWithRange:NSMakeRange(0, 8)] componentsJoinedByString:@"\n"];
    }
    UIView *bubble = [[UIView alloc] init];
    bubble.backgroundColor = [OCTheme surfaceBase];
    bubble.layer.cornerRadius = OCThemeRadiusLarge;
    bubble.layer.borderColor = [OCTheme borderWeak].CGColor;
    bubble.layer.borderWidth = 1;
    bubble.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *label = [[UILabel alloc] init];
    label.text = shownText;
    label.font = [OCTheme scaledFontOfSize:17 weight:UIFontWeightRegular];
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = [OCTheme textStrong];
    label.numberOfLines = 0;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [bubble addSubview:label];
    [cell.contentView addSubview:bubble];

    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [label.topAnchor constraintEqualToAnchor:bubble.topAnchor constant:12],
        [label.leadingAnchor constraintEqualToAnchor:bubble.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:bubble.trailingAnchor constant:-16],
        [label.bottomAnchor constraintEqualToAnchor:bubble.bottomAnchor constant:-12],
        [bubble.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
        [bubble.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [bubble.widthAnchor constraintLessThanOrEqualToAnchor:cell.contentView.widthAnchor multiplier:0.82],
    ]];
    UIView *lastView = bubble;
    BOOL needsFoldToggle = folded || [self.expandedUserKeys containsObject:key];
    if (needsFoldToggle) {
        UIButton *foldButton = [UIButton buttonWithType:UIButtonTypeSystem];
        [foldButton setTitle:(folded ? @"Read more" : @"Show less") forState:UIControlStateNormal];
        foldButton.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
        [foldButton setTitleColor:[OCTheme textInteractive] forState:UIControlStateNormal];
        foldButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
        foldButton.translatesAutoresizingMaskIntoConstraints = NO;
        [foldButton addTarget:self action:@selector(foldButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        foldButton.tag = [self.displayItems indexOfObject:item];
        [cell.contentView addSubview:foldButton];
        [constraints addObjectsFromArray:@[
            [foldButton.topAnchor constraintEqualToAnchor:lastView.bottomAnchor constant:2],
            [foldButton.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        ]];
        lastView = foldButton;
    }
    NSString *sentTime = item[@"sentTime"];
    if ([sentTime isKindOfClass:[NSString class]] && sentTime.length) {
        UILabel *meta = [[UILabel alloc] init];
        meta.text = sentTime;
        meta.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular];
        meta.textColor = [OCTheme textWeak];
        meta.textAlignment = NSTextAlignmentRight;
        meta.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:meta];
        [constraints addObjectsFromArray:@[
            [meta.topAnchor constraintEqualToAnchor:lastView.bottomAnchor constant:2],
            [meta.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        ]];
        lastView = meta;
    }
    [constraints addObject:[lastView.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-6]];
    [NSLayoutConstraint activateConstraints:constraints];
}

- (void)foldButtonTapped:(UIButton *)sender {
    NSInteger row = sender.tag;
    if (row < 0 || row >= (NSInteger)self.displayItems.count) return;
    NSDictionary *item = self.displayItems[row];
    NSString *key = item[@"key"];
    if (![key isKindOfClass:[NSString class]]) return;
    if ([self.expandedUserKeys containsObject:key]) [self.expandedUserKeys removeObject:key];
    else [self.expandedUserKeys addObject:key];
    [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:row inSection:0]] withRowAnimation:UITableViewRowAnimationAutomatic];
}

// Assistant text: no bubble, no avatar, plain flowing text at
// the 17 pt body size with generous line spacing. A quiet
// footer carries a copy button plus the model and duration.
- (void)configureAssistantCell:(UITableViewCell *)cell item:(NSDictionary *)item {
    UILabel *label = [[UILabel alloc] init];
    NSMutableAttributedString *body = [[OCUtil attributedFromMarkdown:item[@"text"] baseFont:[OCTheme scaledFontOfSize:17 weight:UIFontWeightRegular]] mutableCopy];
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineSpacing = 5;
    [body addAttribute:NSParagraphStyleAttributeName value:para range:NSMakeRange(0, body.length)];
    label.attributedText = body;
    label.numberOfLines = 0;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:label];

    NSMutableArray *metaParts = [NSMutableArray array];
    NSString *provider = item[@"provider"];
    NSString *model = item[@"model"];
    if ([provider isKindOfClass:[NSString class]] && provider.length && [model isKindOfClass:[NSString class]] && model.length)
        [metaParts addObject:[NSString stringWithFormat:@"%@ / %@", provider, model]];
    else if ([model isKindOfClass:[NSString class]] && model.length)
        [metaParts addObject:model];
    NSString *duration = item[@"duration"];
    if ([duration isKindOfClass:[NSString class]] && duration.length) [metaParts addObject:duration];
    NSString *metaText = [metaParts componentsJoinedByString:@" · "];

    UIButton *copyButton = [OCHitButton buttonWithType:UIButtonTypeSystem];
    [copyButton setTitle:@"Copy" forState:UIControlStateNormal];
    copyButton.titleLabel.font = [OCTheme scaledFontOfSize:13 weight:UIFontWeightMedium];
    copyButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [copyButton setTitleColor:[OCTheme textBase] forState:UIControlStateNormal];
    copyButton.translatesAutoresizingMaskIntoConstraints = NO;
    [copyButton addTarget:self action:@selector(copyButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self addPressFeedbackToButton:copyButton scale:0.94];
    copyButton.tag = [self.displayItems indexOfObject:item];
    [cell.contentView addSubview:copyButton];

    UILabel *metaLabel = [[UILabel alloc] init];
    metaLabel.text = metaText;
    metaLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    metaLabel.textColor = [OCTheme textWeak];
    metaLabel.numberOfLines = 0;
    metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:metaLabel];

    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:14],
        [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [copyButton.topAnchor constraintEqualToAnchor:label.bottomAnchor constant:8],
        [copyButton.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [copyButton.heightAnchor constraintEqualToConstant:32],
        [copyButton.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
        [metaLabel.centerYAnchor constraintEqualToAnchor:copyButton.centerYAnchor],
        [metaLabel.leadingAnchor constraintEqualToAnchor:copyButton.trailingAnchor constant:12],
        [metaLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
    ]];
}

- (void)copyButtonTapped:(UIButton *)sender {
    NSInteger row = sender.tag;
    if (row < 0 || row >= (NSInteger)self.displayItems.count) return;
    NSString *text = self.displayItems[row][@"text"];
    if ([text isKindOfClass:[NSString class]] && text.length) {
        [UIPasteboard generalPasteboard].string = text;
        [sender setTitle:@"Copied" forState:UIControlStateNormal];
        __weak UIButton *weakButton = sender;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakButton setTitle:@"Copy" forState:UIControlStateNormal];
        });
    }
}

// The last few lines of a running command's output, for the
// live preview under its row.
+ (NSString *)tailLinesOfText:(NSString *)text maxLines:(NSInteger)maxLines {
    NSArray *lines = [text componentsSeparatedByString:@"\n"];
    if ((NSInteger)lines.count <= maxLines) return text;
    return [[lines subarrayWithRange:NSMakeRange(lines.count - maxLines, maxLines)] componentsJoinedByString:@"\n"];
}

// A tool call: one compact row — a status mark, the tool's
// title, its command or key argument, and how long it has been
// running. A running command streams its output live under the
// row; a finished one opens on tap to show the full output.
- (void)configureToolCell:(UITableViewCell *)cell item:(NSDictionary *)item {
    NSString *key = item[@"key"];
    BOOL expanded = [self.expandedKeys containsObject:key];
    NSString *state = item[@"state"];
    BOOL running = [state isEqualToString:@"streaming"] || [state isEqualToString:@"running"];
    BOOL failed = [state isEqualToString:@"error"];
    NSString *output = [item[@"output"] isKindOfClass:[NSString class]] ? item[@"output"] : @"";
    BOOL showOutput = output.length && (running || expanded);

    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:row];

    // A fixed 20 pt status slot keeps every activity title on
    // the same leading edge.
    UIView *statusSlot = [[UIView alloc] init];
    statusSlot.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:statusSlot];
    UIView *statusView = nil;
    if (running) {
        statusView = [self pulsingDotsViewWithDotSize:4 spacing:3];
    } else {
        UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:failed ? @"xmark.circle.fill" : @"checkmark.circle.fill"]];
        mark.tintColor = failed ? [OCTheme error] : [OCTheme success];
        mark.translatesAutoresizingMaskIntoConstraints = NO;
        [mark.widthAnchor constraintEqualToConstant:18].active = YES;
        [mark.heightAnchor constraintEqualToConstant:18].active = YES;
        statusView = mark;
    }
    [statusSlot addSubview:statusView];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = item[@"text"];
    titleLabel.font = [OCTheme scaledFontOfSize:15 weight:UIFontWeightSemibold];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.textColor = [OCTheme textStrong];
    titleLabel.numberOfLines = 1;
    titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:titleLabel];

    // Live elapsed while running, final duration when done.
    // Tabular figures keep the ticking seconds from jittering.
    UILabel *durationLabel = [[UILabel alloc] init];
    NSString *durationText = item[@"duration"];
    if (running) {
        NSNumber *startedAt = item[@"startedAt"];
        if ([startedAt isKindOfClass:[NSNumber class]] && startedAt.longLongValue > 0) {
            long long nowMs = (long long)([[NSDate date] timeIntervalSince1970] * 1000);
            durationText = [OCChatViewController durationTextFromMilliseconds:nowMs - startedAt.longLongValue];
        }
    }
    durationLabel.text = ([durationText isKindOfClass:[NSString class]] && durationText.length) ? durationText : @"";
    durationLabel.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    durationLabel.textColor = [OCTheme textWeak];
    durationLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:durationLabel];

    UIImageView *chevron = nil;
    if (!running && output.length) {
        chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
        chevron.tintColor = [OCTheme textWeak];
        chevron.contentMode = UIViewContentModeCenter;
        chevron.translatesAutoresizingMaskIntoConstraints = NO;
        if (expanded) chevron.transform = CGAffineTransformMakeRotation(M_PI_2);
        [row addSubview:chevron];
    }

    UILabel *detailLabel = [[UILabel alloc] init];
    NSString *detail = item[@"detail"];
    detailLabel.text = ([detail isKindOfClass:[NSString class]] && detail.length) ? detail : @"";
    detailLabel.font = [OCTheme scaledMonospacedFontOfSize:13 weight:UIFontWeightRegular];
    detailLabel.adjustsFontForContentSizeCategory = YES;
    detailLabel.textColor = [OCTheme textBase];
    detailLabel.numberOfLines = 1;
    detailLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:detailLabel];

    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [row.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:6],
        [row.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [statusSlot.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [statusSlot.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
        [statusSlot.widthAnchor constraintEqualToConstant:20],
        [statusSlot.heightAnchor constraintEqualToConstant:20],
        [statusView.centerXAnchor constraintEqualToAnchor:statusSlot.centerXAnchor],
        [statusView.centerYAnchor constraintEqualToAnchor:statusSlot.centerYAnchor],
        [titleLabel.leadingAnchor constraintEqualToAnchor:statusSlot.trailingAnchor constant:8],
        [titleLabel.topAnchor constraintEqualToAnchor:row.topAnchor],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:durationLabel.leadingAnchor constant:-8],
        [durationLabel.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
        [durationLabel.leadingAnchor constraintGreaterThanOrEqualToAnchor:titleLabel.trailingAnchor constant:8],
        [detailLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [detailLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:2],
        [detailLabel.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [detailLabel.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
    ]];
    if (chevron) {
        [constraints addObjectsFromArray:@[
            [chevron.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
            [chevron.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
            [chevron.widthAnchor constraintEqualToConstant:14],
            [chevron.heightAnchor constraintEqualToConstant:14],
            [durationLabel.trailingAnchor constraintEqualToAnchor:chevron.leadingAnchor constant:-4],
        ]];
    } else {
        [constraints addObject:[durationLabel.trailingAnchor constraintEqualToAnchor:row.trailingAnchor]];
    }
    UIView *lastView = row;
    if (showOutput) {
        // Running: the last lines, streaming live. Done and
        // opened: the output from the top, capped for display —
        // a shell call can return tens of KiB, and the cell must
        // not grow to the full 64 KiB the parser keeps.
        NSString *shown = running
            ? [OCChatViewController tailLinesOfText:output maxLines:6]
            : (output.length > 4000 ? [[output substringToIndex:4000] stringByAppendingString:@"\n…"] : output);
        UIView *card = [[UIView alloc] init];
        card.backgroundColor = [OCTheme surfaceRaised];
        card.layer.borderColor = (failed ? [[OCTheme error] colorWithAlphaComponent:0.4] : [OCTheme borderWeak]).CGColor;
        card.layer.borderWidth = 1;
        card.layer.cornerRadius = 12;
        card.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:card];
        UILabel *outputLabel = [[UILabel alloc] init];
        outputLabel.text = shown;
        outputLabel.font = [OCTheme scaledMonospacedFontOfSize:12.5 weight:UIFontWeightRegular];
        outputLabel.adjustsFontForContentSizeCategory = YES;
        outputLabel.textColor = [OCTheme textStrong];
        outputLabel.numberOfLines = 0;
        outputLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:outputLabel];
        [constraints addObjectsFromArray:@[
            [card.topAnchor constraintEqualToAnchor:lastView.bottomAnchor constant:6],
            [card.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:44],
            [card.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [outputLabel.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
            [outputLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
            [outputLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
            [outputLabel.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10],
        ]];
        lastView = card;
    }
    [constraints addObject:[lastView.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-6]];
    [NSLayoutConstraint activateConstraints:constraints];
}

// Thinking: while the agent is still reasoning, the row shows
// "Thinking" with the live tail of the reasoning text under
// it; once done it collapses to "Thought for 12s" and opens on
// tap to show the full text.
- (void)configureReasoningCell:(UITableViewCell *)cell item:(NSDictionary *)item {
    NSString *key = item[@"key"];
    BOOL expanded = [self.expandedKeys containsObject:key];
    BOOL streaming = ![item[@"state"] isEqualToString:@"completed"];
    NSString *text = [item[@"text"] isKindOfClass:[NSString class]] ? item[@"text"] : @"";

    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:row];

    UIView *statusSlot = [[UIView alloc] init];
    statusSlot.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:statusSlot];
    if (streaming) {
        UIView *dots = [self pulsingDotsViewWithDotSize:4 spacing:3];
        [statusSlot addSubview:dots];
        [NSLayoutConstraint activateConstraints:@[
            [dots.centerXAnchor constraintEqualToAnchor:statusSlot.centerXAnchor],
            [dots.centerYAnchor constraintEqualToAnchor:statusSlot.centerYAnchor],
        ]];
    } else if (text.length) {
        UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
        chevron.tintColor = [OCTheme textWeak];
        chevron.contentMode = UIViewContentModeCenter;
        chevron.translatesAutoresizingMaskIntoConstraints = NO;
        if (expanded) chevron.transform = CGAffineTransformMakeRotation(M_PI_2);
        [statusSlot addSubview:chevron];
        [NSLayoutConstraint activateConstraints:@[
            [chevron.centerXAnchor constraintEqualToAnchor:statusSlot.centerXAnchor],
            [chevron.centerYAnchor constraintEqualToAnchor:statusSlot.centerYAnchor],
            [chevron.widthAnchor constraintEqualToConstant:14],
            [chevron.heightAnchor constraintEqualToConstant:14],
        ]];
    }

    UILabel *titleLabel = [[UILabel alloc] init];
    NSString *duration = item[@"duration"];
    if (streaming) titleLabel.text = @"Thinking";
    else if ([duration isKindOfClass:[NSString class]] && duration.length)
        titleLabel.text = [NSString stringWithFormat:@"Thought for %@", duration];
    else titleLabel.text = @"Thought";
    titleLabel.font = [OCTheme scaledFontOfSize:14 weight:UIFontWeightSemibold];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.textColor = [OCTheme textBase];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:titleLabel];

    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [row.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:6],
        [row.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [statusSlot.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [statusSlot.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
        [statusSlot.widthAnchor constraintEqualToConstant:20],
        [statusSlot.heightAnchor constraintEqualToConstant:20],
        [titleLabel.leadingAnchor constraintEqualToAnchor:statusSlot.trailingAnchor constant:8],
        [titleLabel.topAnchor constraintEqualToAnchor:row.topAnchor],
        [titleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:row.trailingAnchor],
        [titleLabel.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
    ]];
    UIView *lastView = row;
    if (streaming && text.length) {
        // The live tail of the reasoning, three lines, updating
        // as tokens arrive.
        UILabel *previewLabel = [[UILabel alloc] init];
        previewLabel.text = [OCChatViewController tailLinesOfText:text maxLines:3];
        previewLabel.font = [OCTheme scaledFontOfSize:14 weight:UIFontWeightRegular];
        previewLabel.adjustsFontForContentSizeCategory = YES;
        previewLabel.textColor = [OCTheme textWeak];
        previewLabel.numberOfLines = 3;
        previewLabel.lineBreakMode = NSLineBreakByTruncatingHead;
        previewLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:previewLabel];
        [constraints addObjectsFromArray:@[
            [previewLabel.topAnchor constraintEqualToAnchor:lastView.bottomAnchor constant:4],
            [previewLabel.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:44],
            [previewLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        ]];
        lastView = previewLabel;
    } else if (!streaming && expanded && text.length) {
        UILabel *bodyLabel = [[UILabel alloc] init];
        NSMutableAttributedString *body = [[OCUtil attributedFromMarkdown:text baseFont:[OCTheme scaledFontOfSize:15 weight:UIFontWeightRegular]] mutableCopy];
        bodyLabel.attributedText = body;
        bodyLabel.numberOfLines = 0;
        bodyLabel.textColor = [OCTheme textBase];
        bodyLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:bodyLabel];
        [constraints addObjectsFromArray:@[
            [bodyLabel.topAnchor constraintEqualToAnchor:lastView.bottomAnchor constant:6],
            [bodyLabel.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:44],
            [bodyLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        ]];
        lastView = bodyLabel;
    }
    [constraints addObject:[lastView.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-6]];
    [NSLayoutConstraint activateConstraints:constraints];
}

// A permission request: an inline Approval card in the thread
// (rounded 12, bordered, eyebrow
// "APPROVAL NEEDED", bold title, three actions). Not a modal
// alert: the user answers in place and the thread keeps working.
- (void)configurePermissionCell:(UITableViewCell *)cell item:(NSDictionary *)item row:(NSInteger)row {
    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [OCTheme surfaceRaised];
    card.layer.borderColor = [OCTheme borderWeak].CGColor;
    card.layer.borderWidth = 1;
    card.layer.cornerRadius = OCThemeRadiusLarge;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:card];

    UILabel *eyebrow = [[UILabel alloc] init];
    eyebrow.text = @"APPROVAL NEEDED";
    eyebrow.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    eyebrow.textColor = [OCTheme textBase];
    eyebrow.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:eyebrow];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = [NSString stringWithFormat:@"Allow %@?", item[@"text"]];
    titleLabel.font = [OCTheme scaledFontOfSize:17 weight:UIFontWeightSemibold];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.textColor = [OCTheme textStrong];
    titleLabel.numberOfLines = 0;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:titleLabel];

    UILabel *messageLabel = [[UILabel alloc] init];
    messageLabel.text = item[@"detail"];
    messageLabel.font = [OCTheme scaledFontOfSize:15 weight:UIFontWeightRegular];
    messageLabel.adjustsFontForContentSizeCategory = YES;
    messageLabel.textColor = [OCTheme textBase];
    messageLabel.numberOfLines = 0;
    messageLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:messageLabel];

    UIButton *onceButton = [self permissionButtonWithTitle:@"Allow once" filled:YES row:row action:@selector(permissionAllowOnce:)];
    UIButton *alwaysButton = [self permissionButtonWithTitle:@"Always allow" filled:NO row:row action:@selector(permissionAllowAlways:)];
    UIButton *denyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [denyButton setTitle:@"Deny" forState:UIControlStateNormal];
    denyButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [denyButton setTitleColor:[OCTheme error] forState:UIControlStateNormal];
    denyButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
    denyButton.translatesAutoresizingMaskIntoConstraints = NO;
    [denyButton addTarget:self action:@selector(permissionDeny:) forControlEvents:UIControlEventTouchUpInside];
    denyButton.tag = row;
    [card addSubview:denyButton];

    [card addSubview:onceButton];
    [card addSubview:alwaysButton];

    [NSLayoutConstraint activateConstraints:@[
        [card.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
        [card.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [card.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
        [eyebrow.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [eyebrow.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [eyebrow.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [titleLabel.topAnchor constraintEqualToAnchor:eyebrow.bottomAnchor constant:6],
        [titleLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [titleLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [messageLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:6],
        [messageLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [messageLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [onceButton.topAnchor constraintEqualToAnchor:messageLabel.bottomAnchor constant:14],
        [onceButton.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [onceButton.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [onceButton.heightAnchor constraintEqualToConstant:44],
        [alwaysButton.topAnchor constraintEqualToAnchor:onceButton.bottomAnchor constant:8],
        [alwaysButton.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [alwaysButton.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [alwaysButton.heightAnchor constraintEqualToConstant:44],
        [denyButton.topAnchor constraintEqualToAnchor:alwaysButton.bottomAnchor constant:4],
        [denyButton.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [denyButton.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12],
        [denyButton.heightAnchor constraintEqualToConstant:32],
    ]];
}

- (UIButton *)permissionButtonWithTitle:(NSString *)title filled:(BOOL)filled row:(NSInteger)row action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    button.layer.cornerRadius = 12;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    if (filled) {
        button.backgroundColor = [OCTheme buttonPrimary];
        [button setTitleColor:[OCTheme onButtonPrimary] forState:UIControlStateNormal];
    } else {
        button.backgroundColor = [UIColor clearColor];
        button.layer.borderColor = [OCTheme borderWeak].CGColor;
        button.layer.borderWidth = 1;
        [button setTitleColor:[OCTheme textStrong] forState:UIControlStateNormal];
    }
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    button.tag = row;
    return button;
}

- (void)permissionAllowOnce:(UIButton *)sender { [self answerPermissionAtRow:sender.tag decision:@"once"]; }
- (void)permissionAllowAlways:(UIButton *)sender { [self answerPermissionAtRow:sender.tag decision:@"always"]; }
- (void)permissionDeny:(UIButton *)sender { [self answerPermissionAtRow:sender.tag decision:@"reject"]; }

- (void)answerPermissionAtRow:(NSInteger)row decision:(NSString *)decision {
    if (row < 0 || row >= (NSInteger)self.displayItems.count) return;
    NSDictionary *item = self.displayItems[row];
    NSString *requestID = item[@"requestID"];
    if (![requestID isKindOfClass:[NSString class]]) return;
    [self replyPermission:requestID decision:decision];
}

#pragma mark - Question forms

- (NSMutableDictionary *)answersForForm:(NSString *)formID {
    NSMutableDictionary *answers = self.formAnswers[formID];
    if (!answers) {
        answers = [NSMutableDictionary dictionary];
        self.formAnswers[formID] = answers;
    }
    return answers;
}

// A field shows unless it is hidden or its when conditions
// fail against the answers given so far.
- (BOOL)formFieldVisible:(NSDictionary *)field answers:(NSDictionary *)answers {
    if ([field[@"hidden"] isKindOfClass:[NSNumber class]] && [field[@"hidden"] boolValue]) return NO;
    id when = field[@"when"];
    if (![when isKindOfClass:[NSArray class]]) return YES;
    for (id raw in (NSArray *)when) {
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *cond = raw;
        NSString *key = cond[@"key"];
        NSString *op = cond[@"op"];
        if (![key isKindOfClass:[NSString class]] || ![op isKindOfClass:[NSString class]]) continue;
        id actual = answers[key];
        id expected = cond[@"value"];
        BOOL equal = (actual == expected) || [actual isEqual:expected] ||
            ([actual isKindOfClass:[NSString class]] && [expected isKindOfClass:[NSString class]] && [actual isEqualToString:expected]) ||
            ([actual isKindOfClass:[NSNumber class]] && [expected isKindOfClass:[NSNumber class]] && [actual isEqualToNumber:expected]);
        if ([op isEqualToString:@"eq"] && !equal) return NO;
        if ([op isEqualToString:@"neq"] && equal) return NO;
    }
    return YES;
}

- (UIButton *)formOptionButtonWithLabel:(NSString *)label description:(NSString *)description
                               selected:(BOOL)selected info:(NSDictionary *)info {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:label ?: @""
        attributes:@{NSFontAttributeName: [OCTheme scaledFontOfSize:15 weight:selected ? UIFontWeightSemibold : UIFontWeightRegular],
                     NSForegroundColorAttributeName: [OCTheme textStrong]}];
    if ([description isKindOfClass:[NSString class]] && description.length) {
        [title appendAttributedString:[[NSAttributedString alloc] initWithString:[@"\n" stringByAppendingString:description]
            attributes:@{NSFontAttributeName: [OCTheme scaledFontOfSize:13 weight:UIFontWeightRegular],
                         NSForegroundColorAttributeName: [OCTheme textBase]}]];
    }
    [button setAttributedTitle:title forState:UIControlStateNormal];
    button.titleLabel.numberOfLines = 0;
    [button setImage:[UIImage systemImageNamed:selected ? @"checkmark.circle.fill" : @"circle"] forState:UIControlStateNormal];
    button.tintColor = selected ? [OCTheme interactive] : [OCTheme textWeak];
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
    button.contentEdgeInsets = UIEdgeInsetsMake(10, 12, 10, 12);
    button.imageEdgeInsets = UIEdgeInsetsMake(0, 0, 0, 10);
    button.layer.cornerRadius = 12;
    button.layer.borderWidth = selected ? 1.5 : 1;
    button.layer.borderColor = (selected ? [OCTheme interactive] : [OCTheme borderWeak]).CGColor;
    button.backgroundColor = selected ? [[OCTheme interactive] colorWithAlphaComponent:0.08] : [UIColor clearColor];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    objc_setAssociatedObject(button, OCFormControlInfoKey, info, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [button addTarget:self action:@selector(formOptionTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self addPressFeedbackToButton:button scale:0.98];
    return button;
}

// A question from the agent: an inline card with the form's
// fields — option rows for choices, a text field for free
// answers, Yes/No for booleans — answered in place. The agent
// stays blocked until Submit or Cancel settles the form.
- (void)configureFormCell:(UITableViewCell *)cell item:(NSDictionary *)item row:(NSInteger)row {
    NSString *formID = item[@"requestID"];
    NSMutableDictionary *answers = [self answersForForm:formID ?: @""];
    NSArray *fields = [item[@"fields"] isKindOfClass:[NSArray class]] ? item[@"fields"] : @[];

    UIView *card = [[UIView alloc] init];
    card.backgroundColor = [OCTheme surfaceRaised];
    card.layer.borderColor = [OCTheme borderWeak].CGColor;
    card.layer.borderWidth = 1;
    card.layer.cornerRadius = OCThemeRadiusLarge;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:card];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:stack];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = item[@"text"];
    titleLabel.font = [OCTheme scaledFontOfSize:17 weight:UIFontWeightSemibold];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.textColor = [OCTheme textStrong];
    titleLabel.numberOfLines = 0;
    [stack addArrangedSubview:titleLabel];

    for (NSInteger fieldIndex = 0; fieldIndex < (NSInteger)fields.count; fieldIndex++) {
        NSDictionary *field = fields[fieldIndex];
        if (![field isKindOfClass:[NSDictionary class]]) continue;
        if (![self formFieldVisible:field answers:answers]) continue;
        NSString *key = field[@"key"];
        NSString *type = field[@"type"];
        if (![key isKindOfClass:[NSString class]] || ![type isKindOfClass:[NSString class]]) continue;

        NSString *fieldTitle = field[@"title"];
        if ([fieldTitle isKindOfClass:[NSString class]] && fieldTitle.length) {
            UILabel *label = [[UILabel alloc] init];
            label.text = fieldTitle;
            label.font = [OCTheme scaledFontOfSize:15 weight:UIFontWeightSemibold];
            label.adjustsFontForContentSizeCategory = YES;
            label.textColor = [OCTheme textStrong];
            label.numberOfLines = 0;
            [stack addArrangedSubview:label];
        }
        NSString *fieldDescription = field[@"description"];
        if ([fieldDescription isKindOfClass:[NSString class]] && fieldDescription.length) {
            UILabel *label = [[UILabel alloc] init];
            label.text = fieldDescription;
            label.font = [OCTheme scaledFontOfSize:14 weight:UIFontWeightRegular];
            label.adjustsFontForContentSizeCategory = YES;
            label.textColor = [OCTheme textBase];
            label.numberOfLines = 0;
            [stack addArrangedSubview:label];
        }

        NSDictionary *baseInfo = @{@"row": @(row), @"field": @(fieldIndex)};
        if ([type isEqualToString:@"boolean"]) {
            id current = answers[key];
            for (NSNumber *value in @[@YES, @NO]) {
                NSMutableDictionary *info = [baseInfo mutableCopy];
                info[@"value"] = value;
                BOOL selected = [current isKindOfClass:[NSNumber class]] && [current isEqualToNumber:value];
                [stack addArrangedSubview:[self formOptionButtonWithLabel:value.boolValue ? @"Yes" : @"No"
                                                               description:nil selected:selected info:info]];
            }
        } else if ([type isEqualToString:@"string"] || [type isEqualToString:@"multiselect"]) {
            NSArray *options = [field[@"options"] isKindOfClass:[NSArray class]] ? field[@"options"] : @[];
            BOOL multi = [type isEqualToString:@"multiselect"];
            for (NSInteger optionIndex = 0; optionIndex < (NSInteger)options.count; optionIndex++) {
                NSDictionary *option = options[optionIndex];
                if (![option isKindOfClass:[NSDictionary class]]) continue;
                NSString *value = option[@"value"];
                NSString *label = option[@"label"];
                if (![value isKindOfClass:[NSString class]]) continue;
                if (![label isKindOfClass:[NSString class]] || !label.length) label = value;
                BOOL selected = NO;
                if (multi) {
                    id current = answers[key];
                    selected = [current isKindOfClass:[NSArray class]] && [(NSArray *)current containsObject:value];
                } else {
                    selected = [answers[key] isEqual:value];
                }
                NSMutableDictionary *info = [baseInfo mutableCopy];
                info[@"value"] = value;
                [stack addArrangedSubview:[self formOptionButtonWithLabel:label description:option[@"description"]
                                                               selected:selected info:info]];
            }
            BOOL custom = [field[@"custom"] isKindOfClass:[NSNumber class]] && [field[@"custom"] boolValue];
            if (!options.count || custom) {
                [stack addArrangedSubview:[self formTextFieldForField:field info:baseInfo answers:answers]];
            }
        } else if ([type isEqualToString:@"number"] || [type isEqualToString:@"integer"]) {
            [stack addArrangedSubview:[self formTextFieldForField:field info:baseInfo answers:answers]];
        } else if ([type isEqualToString:@"external"]) {
            NSString *url = field[@"url"];
            if ([url isKindOfClass:[NSString class]] && url.length) {
                UIButton *open = [UIButton buttonWithType:UIButtonTypeSystem];
                [open setTitle:@"Open link" forState:UIControlStateNormal];
                open.titleLabel.font = [OCTheme scaledFontOfSize:15 weight:UIFontWeightSemibold];
                [open setTitleColor:[OCTheme textInteractive] forState:UIControlStateNormal];
                open.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeft;
                open.translatesAutoresizingMaskIntoConstraints = NO;
                [open.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
                NSMutableDictionary *info = [baseInfo mutableCopy];
                info[@"url"] = url;
                objc_setAssociatedObject(open, OCFormControlInfoKey, info, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                [open addTarget:self action:@selector(formExternalTapped:) forControlEvents:UIControlEventTouchUpInside];
                [stack addArrangedSubview:open];
            }
        }
    }

    UIButton *submit = [UIButton buttonWithType:UIButtonTypeSystem];
    [submit setTitle:@"Submit" forState:UIControlStateNormal];
    submit.titleLabel.font = [OCTheme scaledFontOfSize:16 weight:UIFontWeightSemibold];
    submit.backgroundColor = [OCTheme buttonPrimary];
    [submit setTitleColor:[OCTheme onButtonPrimary] forState:UIControlStateNormal];
    submit.layer.cornerRadius = 12;
    submit.translatesAutoresizingMaskIntoConstraints = NO;
    [submit.heightAnchor constraintEqualToConstant:48].active = YES;
    submit.tag = row;
    [submit addTarget:self action:@selector(formSubmitTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self addPressFeedbackToButton:submit scale:0.98];
    [stack addArrangedSubview:submit];

    UIButton *cancel = [UIButton buttonWithType:UIButtonTypeSystem];
    [cancel setTitle:@"Cancel" forState:UIControlStateNormal];
    cancel.titleLabel.font = [OCTheme scaledFontOfSize:15 weight:UIFontWeightMedium];
    [cancel setTitleColor:[OCTheme textBase] forState:UIControlStateNormal];
    cancel.translatesAutoresizingMaskIntoConstraints = NO;
    [cancel.heightAnchor constraintEqualToConstant:36].active = YES;
    cancel.tag = row;
    [cancel addTarget:self action:@selector(formCancelTapped:) forControlEvents:UIControlEventTouchUpInside];
    [stack addArrangedSubview:cancel];

    [NSLayoutConstraint activateConstraints:@[
        [card.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
        [card.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [card.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [card.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:16],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-16],
    ]];
}

- (UIView *)formTextFieldForField:(NSDictionary *)field info:(NSDictionary *)info answers:(NSDictionary *)answers {
    UIView *wrap = [[UIView alloc] init];
    wrap.layer.borderColor = [OCTheme borderWeak].CGColor;
    wrap.layer.borderWidth = 1;
    wrap.layer.cornerRadius = 12;
    wrap.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap.heightAnchor constraintEqualToConstant:48].active = YES;
    UITextField *textField = [[UITextField alloc] init];
    textField.font = [OCTheme scaledFontOfSize:16 weight:UIFontWeightRegular];
    textField.adjustsFontForContentSizeCategory = YES;
    textField.textColor = [OCTheme textStrong];
    NSString *placeholder = field[@"placeholder"];
    textField.placeholder = ([placeholder isKindOfClass:[NSString class]] && placeholder.length) ? placeholder : @"Type your answer";
    NSString *type = field[@"type"];
    if ([type isEqualToString:@"number"]) textField.keyboardType = UIKeyboardTypeDecimalPad;
    else if ([type isEqualToString:@"integer"]) textField.keyboardType = UIKeyboardTypeNumberPad;
    id current = answers[field[@"key"] ?: @""];
    if ([current isKindOfClass:[NSString class]]) textField.text = current;
    textField.translatesAutoresizingMaskIntoConstraints = NO;
    objc_setAssociatedObject(textField, OCFormControlInfoKey, info, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [textField addTarget:self action:@selector(formTextChanged:) forControlEvents:UIControlEventEditingChanged];
    [textField addTarget:self action:@selector(formTextBegan:) forControlEvents:UIControlEventEditingDidBegin];
    [textField addTarget:self action:@selector(formTextEnded:) forControlEvents:UIControlEventEditingDidEnd];
    [wrap addSubview:textField];
    [NSLayoutConstraint activateConstraints:@[
        [textField.leadingAnchor constraintEqualToAnchor:wrap.leadingAnchor constant:12],
        [textField.trailingAnchor constraintEqualToAnchor:wrap.trailingAnchor constant:-12],
        [textField.centerYAnchor constraintEqualToAnchor:wrap.centerYAnchor],
    ]];
    return wrap;
}

- (NSDictionary *)formItemAtRow:(NSInteger)row field:(NSDictionary **)fieldOut info:(NSDictionary *)info {
    if (row < 0 || row >= (NSInteger)self.displayItems.count) return nil;
    NSDictionary *item = self.displayItems[row];
    if (![item[@"kind"] isEqualToString:@"form"]) return nil;
    if (fieldOut) {
        NSInteger fieldIndex = [info[@"field"] integerValue];
        NSArray *fields = item[@"fields"];
        *fieldOut = ([fields isKindOfClass:[NSArray class]] && fieldIndex >= 0 && fieldIndex < (NSInteger)fields.count)
            ? fields[fieldIndex] : nil;
    }
    return item;
}

- (void)formOptionTapped:(UIButton *)sender {
    NSDictionary *info = objc_getAssociatedObject(sender, OCFormControlInfoKey);
    NSDictionary *field = nil;
    NSDictionary *item = [self formItemAtRow:[info[@"row"] integerValue] field:&field info:info];
    if (!item || !field) return;
    NSMutableDictionary *answers = [self answersForForm:item[@"requestID"] ?: @""];
    NSString *key = field[@"key"];
    if (![key isKindOfClass:[NSString class]]) return;
    if ([field[@"type"] isEqualToString:@"multiselect"]) {
        NSMutableArray *selected = [answers[key] isKindOfClass:[NSArray class]] ? [answers[key] mutableCopy] : [NSMutableArray array];
        if ([selected containsObject:info[@"value"]]) [selected removeObject:info[@"value"]];
        else if (info[@"value"]) [selected addObject:info[@"value"]];
        answers[key] = selected;
    } else {
        answers[key] = info[@"value"];
    }
    [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:[info[@"row"] integerValue] inSection:0]]
                          withRowAnimation:UITableViewRowAnimationNone];
}

- (void)formTextBegan:(UITextField *)sender {
    (void)sender;
    self.formEditing = YES;
}

- (void)formTextEnded:(UITextField *)sender {
    (void)sender;
    self.formEditing = NO;
    [self.tableView reloadData];
}

- (void)formTextChanged:(UITextField *)sender {
    NSDictionary *info = objc_getAssociatedObject(sender, OCFormControlInfoKey);
    NSDictionary *field = nil;
    NSDictionary *item = [self formItemAtRow:[info[@"row"] integerValue] field:&field info:info];
    if (!item || !field) return;
    NSString *key = field[@"key"];
    if (![key isKindOfClass:[NSString class]]) return;
    [self answersForForm:item[@"requestID"] ?: @""][key] = sender.text ?: @"";
}

- (void)formExternalTapped:(UIButton *)sender {
    NSDictionary *info = objc_getAssociatedObject(sender, OCFormControlInfoKey);
    NSURL *url = [NSURL URLWithString:info[@"url"] ?: @""];
    if (url) [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
}

- (void)formSubmitTapped:(UIButton *)sender {
    NSDictionary *item = [self formItemAtRow:sender.tag field:nil info:@{}];
    if (!item) return;
    NSString *formID = item[@"requestID"];
    NSDictionary *answers = [self answersForForm:formID ?: @""];
    NSMutableDictionary *answer = [NSMutableDictionary dictionary];
    for (NSDictionary *field in item[@"fields"] ?: @[]) {
        if (![field isKindOfClass:[NSDictionary class]]) continue;
        if (![self formFieldVisible:field answers:answers]) continue;
        NSString *key = field[@"key"];
        NSString *type = field[@"type"];
        if (![key isKindOfClass:[NSString class]] || [type isEqualToString:@"external"]) continue;
        id value = answers[key];
        BOOL required = [field[@"required"] isKindOfClass:[NSNumber class]] && [field[@"required"] boolValue];
        BOOL missing = !value ||
            ([value isKindOfClass:[NSString class]] && ![((NSString *)value) stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length) ||
            ([value isKindOfClass:[NSArray class]] && !((NSArray *)value).count);
        if (missing) {
            if (required) {
                NSString *fieldTitle = field[@"title"];
                NSString *name = ([fieldTitle isKindOfClass:[NSString class]] && fieldTitle.length) ? fieldTitle : @"the question";
                [self showError:[NSError errorWithDomain:@"OC" code:-1 userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Answer %@ first.", name]}]];
                return;
            }
            continue;
        }
        if ([type isEqualToString:@"number"] || [type isEqualToString:@"integer"]) {
            NSString *text = [value isKindOfClass:[NSString class]] ? value : [value description];
            answer[key] = [type isEqualToString:@"integer"] ? @([text longLongValue]) : @([text doubleValue]);
        } else {
            answer[key] = value;
        }
    }
    sender.enabled = NO;
    __weak typeof(self) weakSelf = self;
    [[self serverClient] replyForm:formID sessionID:self.sessionID answer:answer completion:^(NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error) {
            sender.enabled = YES;
            [strongSelf showError:error];
            return;
        }
        [strongSelf.formAnswers removeObjectForKey:formID ?: @""];
        [strongSelf checkForms];
        [strongSelf reloadMessages];
    }];
}

- (void)formCancelTapped:(UIButton *)sender {
    NSDictionary *item = [self formItemAtRow:sender.tag field:nil info:@{}];
    if (!item) return;
    NSString *formID = item[@"requestID"];
    sender.enabled = NO;
    __weak typeof(self) weakSelf = self;
    [[self serverClient] cancelForm:formID sessionID:self.sessionID completion:^(NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error) {
            sender.enabled = YES;
            [strongSelf showError:error];
            return;
        }
        [strongSelf.formAnswers removeObjectForKey:formID ?: @""];
        [strongSelf checkForms];
        [strongSelf reloadMessages];
    }];
}

@end
