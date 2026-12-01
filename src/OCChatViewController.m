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
@property (nonatomic, strong) UIVisualEffectView *attachGlassEffectView;
@property (nonatomic, strong) UIVisualEffectView *modelChipGlassEffectView;
@property (nonatomic, strong) UIVisualEffectView *sendGlassEffectView;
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
@property (nonatomic, strong) OCServerClient *client;
@property (nonatomic, strong, nullable) NSTimer *pollTimer;
@property (nonatomic, assign) BOOL waitingForReply;
@property (nonatomic, strong) NSMutableSet *expandedKeys; // keys of expanded tool/reasoning/shell rows
@property (nonatomic, strong) NSMutableSet *expandedUserKeys; // keys of unfolded user bubbles
@property (nonatomic, copy, nullable) NSString *currentModelID;
@property (nonatomic, copy, nullable) NSString *currentProviderID;
@property (nonatomic, assign) BOOL loadError;
@property (nonatomic, strong) UIView *pillsContainer;
@property (nonatomic, strong) UIStackView *pillsStack;
@property (nonatomic, strong) NSLayoutConstraint *pillsHeightConstraint;
@property (nonatomic, strong) UIButton *needsYouPill;
@property (nonatomic, strong) UIButton *todosPill;
@property (nonatomic, strong) UIButton *changesPill;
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
        _pendingAttachments = [NSMutableArray array];
        _expandedKeys = [NSMutableSet set];
        _expandedUserKeys = [NSMutableSet set];
        self.hidesBottomBarWhenPushed = YES;
        NSString *title = session[@"title"];
        self.title = ([title isKindOfClass:[NSString class]] && title.length) ? title : @"New thread";
        id model = session[@"model"];
        if ([model isKindOfClass:[NSDictionary class]]) {
            if ([model[@"id"] isKindOfClass:[NSString class]]) _currentModelID = model[@"id"];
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
    self.tableView.contentInset = UIEdgeInsetsMake(0, 0, 16, 0);
    [self.view addSubview:self.tableView];

    // Inline error banner: a short reason at the top of the thread
    // when a send, model pick or permission reply fails. It hides
    // itself after a few seconds; errorBannerToken keeps a stale
    // hide from dismissing a newer message.
    self.errorBanner = [[UIView alloc] init];
    self.errorBanner.backgroundColor = [OCTheme surfaceRaised];
    self.errorBanner.layer.borderColor = [OCTheme borderWeak].CGColor;
    self.errorBanner.layer.borderWidth = 1;
    self.errorBanner.layer.cornerRadius = 12;
    self.errorBanner.hidden = YES;
    self.errorBanner.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.errorBanner];
    self.errorBannerLabel = [[UILabel alloc] init];
    self.errorBannerLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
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

// One Liquid Glass surface behind a composer button's icon or
// label. The button itself stays clear; the glass view fills it
// and takes no touches, so the button keeps its normal target,
// highlight, and accessibility behaviour. Older iOS has no glass
// effect, so the surface falls back to a translucent theme fill.
- (UIVisualEffectView *)addGlassBackgroundToButton:(UIButton *)button cornerRadius:(CGFloat)cornerRadius {
    UIVisualEffectView *glass = [OCTheme liquidGlassEffectView];
    if (!glass.effect) glass.backgroundColor = [OCTheme composerControlBackground];
    glass.layer.cornerRadius = cornerRadius;
    glass.clipsToBounds = YES;
    glass.userInteractionEnabled = NO;
    [button addSubview:glass];
    [button sendSubviewToBack:glass];
    [NSLayoutConstraint activateConstraints:@[
        [glass.topAnchor constraintEqualToAnchor:button.topAnchor],
        [glass.leadingAnchor constraintEqualToAnchor:button.leadingAnchor],
        [glass.trailingAnchor constraintEqualToAnchor:button.trailingAnchor],
        [glass.bottomAnchor constraintEqualToAnchor:button.bottomAnchor],
    ]];
    return glass;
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
    self.composer.font = [UIFont systemFontOfSize:16];
    self.composer.textColor = [OCTheme textStrong];
    self.composer.delegate = self;
    self.composer.scrollEnabled = NO;
    self.composer.textContainerInset = UIEdgeInsetsMake(10, 6, 2, 6);
    self.composer.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:self.composer];

    self.composerPlaceholder = [[UILabel alloc] init];
    self.composerPlaceholder.text = @"Ask anything";
    self.composerPlaceholder.font = [UIFont systemFontOfSize:16];
    self.composerPlaceholder.textColor = [OCTheme textBase];
    self.composerPlaceholder.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:self.composerPlaceholder];

    // Grok's + is a glass circle with a small white + on top,
    // not a solid filled disc.
    self.attachButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *plusConfig = [UIImageSymbolConfiguration configurationWithPointSize:13 weight:UIImageSymbolWeightMedium];
    [self.attachButton setImage:[UIImage systemImageNamed:@"plus" withConfiguration:plusConfig] forState:UIControlStateNormal];
    self.attachButton.tintColor = [OCTheme textStrong];
    self.attachButton.backgroundColor = [UIColor clearColor];
    self.attachButton.layer.cornerRadius = 16;
    self.attachButton.clipsToBounds = YES;
    self.attachButton.accessibilityLabel = @"Attach";
    [self.attachButton addTarget:self action:@selector(attachButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    self.attachButton.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:self.attachButton];
    self.attachGlassEffectView = [self addGlassBackgroundToButton:self.attachButton cornerRadius:16];

    // The model chip is a glass pill, like Grok's mode chip:
    // the model name and chevron sit inside a capsule surface.
    self.modelChipButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.modelChipButton setTitle:[self modelChipTitle] forState:UIControlStateNormal];
    self.modelChipButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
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
    [content addSubview:self.modelChipButton];
    self.modelChipGlassEffectView = [self addGlassBackgroundToButton:self.modelChipButton cornerRadius:16];

    // The send control is a glass circle too. Its icon stays the
    // regular up arrow; updateSendButton only dims the whole
    // control when there is nothing to send.
    self.sendButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.sendButton.backgroundColor = [UIColor clearColor];
    self.sendButton.layer.cornerRadius = 16;
    self.sendButton.clipsToBounds = YES;
    self.sendButton.accessibilityLabel = @"Send";
    self.sendButton.translatesAutoresizingMaskIntoConstraints = NO;
    [self.sendButton addTarget:self action:@selector(sendTapped) forControlEvents:UIControlEventTouchUpInside];
    [content addSubview:self.sendButton];
    self.sendGlassEffectView = [self addGlassBackgroundToButton:self.sendButton cornerRadius:16];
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
        [self.attachButton.topAnchor constraintEqualToAnchor:self.composer.bottomAnchor constant:2],
        [self.attachButton.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:12],
        [self.attachButton.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-10],
        [self.attachButton.widthAnchor constraintEqualToConstant:32],
        [self.attachButton.heightAnchor constraintEqualToConstant:32],
        [self.modelChipButton.centerYAnchor constraintEqualToAnchor:self.attachButton.centerYAnchor],
        [self.modelChipButton.leadingAnchor constraintEqualToAnchor:self.attachButton.trailingAnchor constant:8],
        [self.modelChipButton.trailingAnchor constraintLessThanOrEqualToAnchor:self.sendButton.leadingAnchor constant:-8],
        [self.modelChipButton.heightAnchor constraintEqualToConstant:32],
        [self.sendButton.centerYAnchor constraintEqualToAnchor:self.attachButton.centerYAnchor],
        [self.sendButton.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-12],
        [self.sendButton.widthAnchor constraintEqualToConstant:32],
        [self.sendButton.heightAnchor constraintEqualToConstant:32],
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
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"] menu:menu];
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
    [self.pillsStack addArrangedSubview:self.needsYouPill];
    [self.pillsStack addArrangedSubview:self.todosPill];
    [self.pillsStack addArrangedSubview:self.changesPill];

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
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    button.backgroundColor = [OCTheme surfaceRaised];
    button.layer.borderColor = [OCTheme borderWeak].CGColor;
    button.layer.borderWidth = 1;
    button.layer.cornerRadius = 16;
    button.contentEdgeInsets = UIEdgeInsetsMake(0, 12, 0, 12);
    [button setTitleColor:[OCTheme textBase] forState:UIControlStateNormal];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.hidden = YES;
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
    BOOL needsYou = self.pendingPermissions.count > 0;
    [self.needsYouPill setTitle:[NSString stringWithFormat:@"Needs you · %ld", (long)self.pendingPermissions.count] forState:UIControlStateNormal];
    self.needsYouPill.hidden = !needsYou;
    if (needsYou) {
        // Amber, the reference's needs-you hint: tinted fill,
        // amber text, amber border.
        self.needsYouPill.backgroundColor = [[OCTheme warning] colorWithAlphaComponent:0.12];
        self.needsYouPill.layer.borderColor = [[OCTheme warning] colorWithAlphaComponent:0.4].CGColor;
        [self.needsYouPill setTitleColor:[OCTheme warning] forState:UIControlStateNormal];
    }
    BOOL hasTodos = self.todosTotal > 0;
    [self.todosPill setTitle:[NSString stringWithFormat:@"Todos · %ld of %ld", (long)self.todosDone, (long)self.todosTotal] forState:UIControlStateNormal];
    self.todosPill.hidden = !hasTodos;
    BOOL hasChanges = self.diffFileCount > 0;
    [self.changesPill setTitle:[NSString stringWithFormat:@"Review changes · %ld file%@", (long)self.diffFileCount, self.diffFileCount == 1 ? @"" : @"s"] forState:UIControlStateNormal];
    self.changesPill.hidden = !hasChanges;
    self.pillsHeightConstraint.constant = (needsYou || hasTodos || hasChanges) ? 36 : 0;
    self.pillsContainer.hidden = !(needsYou || hasTodos || hasChanges);
    [self updateChatInsets];
}

- (void)scrollToFirstPermission {
    for (NSInteger i = 0; i < (NSInteger)self.displayItems.count; i++) {
        if ([self.displayItems[i][@"kind"] isEqualToString:@"permission"]) {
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
    NSString *name = self.currentModelID.length ? self.currentModelID : @"Choose a model";
    return [name stringByAppendingString:@"  ⌄"];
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
    self.sendButton.alpha = active ? 1.0 : 0.4;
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
            NSString *shellOutput = message[@"output"];
            if (![shellOutput isKindOfClass:[NSString class]]) shellOutput = @"";
            if (shellOutput.length > 65536) shellOutput = [shellOutput substringFromIndex:shellOutput.length - 65536];
            [items addObject:@{@"kind": @"tool", @"role": role, @"text": @"shell", @"detail": command, @"output": shellOutput, @"state": shellStatus, @"model": modelID, @"provider": providerID, @"duration": duration, @"sentTime": sentTime, @"key": messageID}];
            messageIndex++;
            continue;
        }
        if (![parts isKindOfClass:[NSArray class]] || !parts.count) {
            NSString *text = message[@"text"];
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
                    id input = state[@"input"];
                    if ([input isKindOfClass:[NSDictionary class]]) {
                        detail = input[@"command"] ?: input[@"filePath"] ?: input[@"path"] ?: input[@"pattern"] ?: input[@"query"] ?: input[@"url"] ?: @"";
                        if (![detail isKindOfClass:[NSString class]]) detail = @"";
                    } else if ([input isKindOfClass:[NSString class]]) {
                        // A streaming state's input is a plain string.
                        detail = input;
                    }
                    // 2.3.0 has no state.output: completed/error
                    // output is state.content (see textFromToolContent).
                    output = [OCChatViewController textFromToolContent:state[@"content"]];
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
                [items addObject:@{@"kind": @"tool", @"role": role, @"text": tool, @"detail": detail, @"output": output, @"state": status, @"model": modelID, @"provider": providerID, @"duration": duration, @"sentTime": sentTime, @"key": key}];
            } else if ([type isEqualToString:@"reasoning"] && [part[@"text"] isKindOfClass:[NSString class]] && ((NSString *)part[@"text"]).length) {
                [items addObject:@{@"kind": @"reasoning", @"role": @"reasoning", @"text": part[@"text"], @"detail": @"", @"output": @"", @"model": modelID, @"provider": providerID, @"duration": duration, @"sentTime": sentTime, @"key": key}];
            }
            partIndex++;
        }
        messageIndex++;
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
}

// One rebuild from the last fetched messages plus the current
// pending permissions. Both reloadMessages and checkPermissions
// funnel here, so neither calls the other.
- (void)rebuildDisplayItemsPreservingScroll:(BOOL)wasNearBottom {
    NSArray *chronological = [[(self.lastMessages ?: @[]) reverseObjectEnumerator] allObjects];
    NSMutableArray *items = [[OCChatViewController displayItemsFromMessages:chronological] mutableCopy];
    [items addObjectsFromArray:[OCChatViewController permissionItemsFromRequests:self.pendingPermissions]];
    self.displayItems = items;
    [self.tableView reloadData];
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
    CABasicAnimation *ringGrow = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    ringGrow.fromValue = @1.0;
    ringGrow.toValue = @1.28;
    ringGrow.duration = 1.6;
    ringGrow.repeatCount = HUGE_VALF;
    ringGrow.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    ringGrow.removedOnCompletion = NO;
    [ring.layer addAnimation:ringGrow forKey:@"ocRingGrow"];
    CABasicAnimation *ringFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    ringFade.fromValue = @0.55;
    ringFade.toValue = @0.0;
    ringFade.duration = 1.6;
    ringFade.repeatCount = HUGE_VALF;
    ringFade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    ringFade.removedOnCompletion = NO;
    [ring.layer addAnimation:ringFade forKey:@"ocRingFade"];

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
    [mark.layer addAnimation:breathe forKey:@"ocMarkBreathe"];

    UILabel *label = [[UILabel alloc] init];
    label.text = @"Working";
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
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
        self.errorBanner.hidden = NO;
        self.errorBannerToken++;
        NSInteger token = self.errorBannerToken;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (token == self.errorBannerToken) {
                self.errorBanner.hidden = YES;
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
    picker.selectionChanged = ^(NSString *modelID, NSString *providerID) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.currentModelID = modelID;
        strongSelf.currentProviderID = providerID;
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
    // Any session/message/permission/tool event refreshes this thread.
    if ([type containsString:@"message"] || [type containsString:@"session"] ||
        [type containsString:@"permission"] || [type containsString:@"tool"]) {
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
    bubble.layer.cornerRadius = OCThemeRadiusSmall;
    bubble.layer.borderColor = [OCTheme borderWeak].CGColor;
    bubble.layer.borderWidth = 1;
    bubble.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *label = [[UILabel alloc] init];
    label.text = shownText;
    label.font = [UIFont systemFontOfSize:16];
    label.textColor = [OCTheme textStrong];
    label.numberOfLines = 0;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [bubble addSubview:label];
    [cell.contentView addSubview:bubble];

    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [label.topAnchor constraintEqualToAnchor:bubble.topAnchor constant:10],
        [label.leadingAnchor constraintEqualToAnchor:bubble.leadingAnchor constant:14],
        [label.trailingAnchor constraintEqualToAnchor:bubble.trailingAnchor constant:-14],
        [label.bottomAnchor constraintEqualToAnchor:bubble.bottomAnchor constant:-10],
        [bubble.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:6],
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
        meta.font = [UIFont systemFontOfSize:12];
        meta.textColor = [OCTheme textBase];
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

// Assistant text, OpenCode Mobile's way: no bubble, no avatar,
// plain flowing text at 16px with 4pt line spacing. A faint footer
// carries a copy button plus the model and duration.
- (void)configureAssistantCell:(UITableViewCell *)cell item:(NSDictionary *)item {
    UILabel *label = [[UILabel alloc] init];
    NSMutableAttributedString *body = [[OCUtil attributedFromMarkdown:item[@"text"] baseFont:[UIFont systemFontOfSize:16]] mutableCopy];
    NSMutableParagraphStyle *para = [[NSMutableParagraphStyle alloc] init];
    para.lineSpacing = 4;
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

    UIButton *copyButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [copyButton setTitle:@"Copy" forState:UIControlStateNormal];
    copyButton.titleLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    [copyButton setTitleColor:[OCTheme textBase] forState:UIControlStateNormal];
    copyButton.translatesAutoresizingMaskIntoConstraints = NO;
    [copyButton addTarget:self action:@selector(copyButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
    copyButton.tag = [self.displayItems indexOfObject:item];
    [cell.contentView addSubview:copyButton];

    UILabel *metaLabel = [[UILabel alloc] init];
    metaLabel.text = metaText;
    metaLabel.font = [UIFont systemFontOfSize:12];
    metaLabel.textColor = [OCTheme textBase];
    metaLabel.numberOfLines = 0;
    metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:metaLabel];

    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
        [label.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [label.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [copyButton.topAnchor constraintEqualToAnchor:label.bottomAnchor constant:6],
        [copyButton.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [copyButton.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
        [metaLabel.centerYAnchor constraintEqualToAnchor:copyButton.centerYAnchor],
        [metaLabel.leadingAnchor constraintEqualToAnchor:copyButton.trailingAnchor constant:12],
        [metaLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [metaLabel.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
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

// A tool call: one compact row — a status mark,
// the tool name, and its main argument — that opens to show the
// output. Streaming or running gets pulsing dots; completed
// gets a green check; error gets a red cross.
- (void)configureToolCell:(UITableViewCell *)cell item:(NSDictionary *)item {
    NSString *key = item[@"key"];
    BOOL expanded = [self.expandedKeys containsObject:key];
    NSString *state = item[@"state"];
    BOOL running = [state isEqualToString:@"streaming"] || [state isEqualToString:@"running"];
    BOOL failed = [state isEqualToString:@"error"];

    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:row];

    UIView *statusView = nil;
    if (running) {
        statusView = [self pulsingDotsViewWithDotSize:4 spacing:3];
    } else {
        UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:failed ? @"xmark.circle.fill" : @"checkmark.circle.fill"]];
        mark.tintColor = failed ? [OCTheme error] : [OCTheme success];
        mark.translatesAutoresizingMaskIntoConstraints = NO;
        [mark.widthAnchor constraintEqualToConstant:20].active = YES;
        [mark.heightAnchor constraintEqualToConstant:20].active = YES;
        statusView = mark;
    }
    [row addSubview:statusView];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = item[@"text"];
    titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    titleLabel.textColor = [OCTheme textStrong];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:titleLabel];

    UILabel *detailLabel = [[UILabel alloc] init];
    NSString *detail = item[@"detail"];
    detailLabel.text = ([detail isKindOfClass:[NSString class]] && detail.length) ? detail : @"";
    detailLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    detailLabel.textColor = [OCTheme textBase];
    detailLabel.numberOfLines = 1;
    detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:detailLabel];

    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [row.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
        [row.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [statusView.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [statusView.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [titleLabel.leadingAnchor constraintEqualToAnchor:statusView.trailingAnchor constant:8],
        [titleLabel.topAnchor constraintEqualToAnchor:row.topAnchor],
        [titleLabel.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [detailLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [detailLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:2],
        [detailLabel.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [detailLabel.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
    ]];
    UIView *lastView = row;
    NSString *output = item[@"output"];
    if (expanded && [output isKindOfClass:[NSString class]] && output.length) {
        // The expanded output is a mono card, capped for display:
        // a shell call can return tens of KiB, and the cell must
        // not grow to the full 64 KiB the parser keeps.
        NSString *shown = output.length > 4000 ? [[output substringToIndex:4000] stringByAppendingString:@"\n…"] : output;
        UIView *card = [[UIView alloc] init];
        card.backgroundColor = [OCTheme surfaceRaised];
        card.layer.borderColor = [OCTheme borderWeak].CGColor;
        card.layer.borderWidth = 1;
        card.layer.cornerRadius = 12;
        card.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:card];
        UILabel *outputLabel = [[UILabel alloc] init];
        outputLabel.text = shown;
        outputLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
        outputLabel.textColor = [OCTheme textStrong];
        outputLabel.numberOfLines = 0;
        outputLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [card addSubview:outputLabel];
        [constraints addObjectsFromArray:@[
            [card.topAnchor constraintEqualToAnchor:lastView.bottomAnchor constant:6],
            [card.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [card.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
            [outputLabel.topAnchor constraintEqualToAnchor:card.topAnchor constant:10],
            [outputLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:12],
            [outputLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-12],
            [outputLabel.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-10],
        ]];
        lastView = card;
    }
    [constraints addObject:[lastView.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]];
    [NSLayoutConstraint activateConstraints:constraints];
}

// Thinking: a compact bare row, no card.
// "Thinking" while the agent is still on it, "Thought" + the
// elapsed time once done. Opening shows the reasoning text.
- (void)configureReasoningCell:(UITableViewCell *)cell item:(NSDictionary *)item {
    NSString *key = item[@"key"];
    BOOL expanded = [self.expandedKeys containsObject:key];
    UIView *row = [[UIView alloc] init];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:row];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = expanded ? @"Thought" : @"Thinking";
    titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    titleLabel.textColor = [OCTheme textStrong];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:titleLabel];

    UILabel *subtitleLabel = [[UILabel alloc] init];
    NSString *duration = item[@"duration"];
    subtitleLabel.text = ([duration isKindOfClass:[NSString class]] && duration.length) ? duration : @"";
    subtitleLabel.font = [UIFont systemFontOfSize:14];
    subtitleLabel.textColor = [OCTheme textBase];
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:subtitleLabel];

    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [row.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
        [row.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [titleLabel.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [titleLabel.topAnchor constraintEqualToAnchor:row.topAnchor],
        [titleLabel.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [subtitleLabel.leadingAnchor constraintEqualToAnchor:titleLabel.trailingAnchor constant:8],
        [subtitleLabel.centerYAnchor constraintEqualToAnchor:titleLabel.centerYAnchor],
        [subtitleLabel.trailingAnchor constraintLessThanOrEqualToAnchor:row.trailingAnchor],
    ]];
    UIView *lastView = row;
    if (expanded) {
        UILabel *bodyLabel = [[UILabel alloc] init];
        NSMutableAttributedString *body = [[OCUtil attributedFromMarkdown:item[@"text"] baseFont:[UIFont systemFontOfSize:14]] mutableCopy];
        bodyLabel.attributedText = body;
        bodyLabel.numberOfLines = 0;
        bodyLabel.textColor = [OCTheme textBase];
        bodyLabel.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:bodyLabel];
        [constraints addObjectsFromArray:@[
            [bodyLabel.topAnchor constraintEqualToAnchor:lastView.bottomAnchor constant:6],
            [bodyLabel.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
            [bodyLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        ]];
        lastView = bodyLabel;
    }
    [constraints addObject:[lastView.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8]];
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
    card.layer.cornerRadius = OCThemeRadiusMedium;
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
    titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    titleLabel.textColor = [OCTheme textStrong];
    titleLabel.numberOfLines = 0;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:titleLabel];

    UILabel *messageLabel = [[UILabel alloc] init];
    messageLabel.text = item[@"detail"];
    messageLabel.font = [UIFont systemFontOfSize:14];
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

@end
