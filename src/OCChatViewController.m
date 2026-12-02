// OCChatViewController - native t3code-style chat (see the header).
#import "OCChatViewController.h"
#import "OCServerClient.h"
#import "OCEngine.h"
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
// Turn tracking: the Working state follows the server's real
// busy state, not just the local send. turnStartedAtMs is when
// the prompt went out; sawBusyForTurn records that the server
// actually started this turn's execution (its time.busy moved
// past the previous idle); turnEndedIdle records a terminal
// idle for this turn, which is what lets a contentless turn
// render its No reply row instead of blank space.
@property (nonatomic, assign) long long turnStartedAtMs;
@property (nonatomic, assign) BOOL sawBusyForTurn;
@property (nonatomic, assign) BOOL turnEndedIdle;
@property (nonatomic, assign) BOOL userInterruptedTurn;
@property (nonatomic, assign) BOOL finishingTurn;
@property (nonatomic, assign) BOOL loggedWaitingForStart;
@property (nonatomic, copy, nullable) NSString *lastPromptText;
@property (nonatomic, strong, nullable) NSArray *lastPromptFiles;
@property (nonatomic, assign) long long lastSessionBusyMs;
@property (nonatomic, assign) long long lastSessionIdleMs;
@property (nonatomic, copy, nullable) NSString *lastSessionOutcome;
@property (nonatomic, assign) BOOL messagesFetchFailing;
@property (nonatomic, assign) BOOL statusFetchFailing;
@property (nonatomic, copy, nullable) NSString *lastBanneredErrorKey;
@property (nonatomic, copy, nullable) NSString *lastLoggedRetryKey;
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
// Pending new chat: the screen opened on a placeholder and
// the server session is still being created. A prompt sent
// in this window queues and goes out when the ID lands.
@property (nonatomic, assign) BOOL sessionCreationInFlight;
@property (nonatomic, assign) NSUInteger sessionCreationAttempts;
@property (nonatomic, assign) BOOL sessionCreationFailed;
@property (nonatomic, copy, nullable) NSString *queuedPromptText;
@property (nonatomic, strong, nullable) NSArray *queuedPromptFiles;
@property (nonatomic, assign) BOOL desiredModelPending;
// Request discipline: one fetch of each kind at a time, poll
// ticks skip while a fetch runs, and timeouts back the poll
// interval off instead of hammering a busy server.
@property (nonatomic, assign) BOOL messagesFetchInFlight;
@property (nonatomic, strong) NSMutableArray *pendingMessageCompletions;
@property (nonatomic, assign) BOOL statusFetchInFlight;
@property (nonatomic, assign) BOOL permissionsFetchInFlight;
@property (nonatomic, assign) BOOL formsFetchInFlight;
@property (nonatomic, assign) BOOL pillsFetchInFlight;
@property (nonatomic, assign) NSTimeInterval pollInterval;
@property (nonatomic, assign) BOOL eventReloadScheduled;
@property (nonatomic, strong, nullable) NSDate *lastEventReloadAt;
@property (nonatomic, assign) BOOL initialLoadDone;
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
        _pendingMessageCompletions = [NSMutableArray array];
        _pollInterval = 2.0;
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

- (NSString *)sessionID {
    id value = self.session[@"id"];
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

- (BOOL)sessionCreationPending { return !self.sessionID.length; }

- (void)dealloc {
    [self.pollTimer invalidate];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.client stopEventStream];
    [OCServerClient setTurnActive:NO];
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

    // First paint never waits on the network: loads start in
    // viewWillAppear, after the screen is up. The old code
    // loaded here and again in viewWillAppear, doubling every
    // fetch on open.
    [self updateEmptyState];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if ([self sessionCreationPending]) {
        // Placeholder chat: create the server session in the
        // background; the composer already accepts typing and
        // a send queues until the ID lands.
        [self startSessionCreationIfNeeded];
        [self updateEmptyState];
        return;
    }
    self.serverClient.eventDelegate = self;
    [self.serverClient startEventStream];
    // Coming back to a chat that is mid-turn (or that settled
    // while away) must restore the real state: refetch, and
    // let the busy clock restart Working if the server is
    // still running this session.
    [self reloadMessages];
    [self pollSessionStatus];
    if (!self.initialLoadDone) {
        self.initialLoadDone = YES;
        // Pills (todos + diff) load after the first paint, not
        // in front of it.
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakSelf refreshPills];
        });
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.serverClient stopEventStream];
    [self stopPollingWithReason:@"view-hidden"];
}

#pragma mark - Pending session creation

- (void)startSessionCreationIfNeeded {
    if (![self sessionCreationPending] || self.sessionCreationInFlight) return;
    self.sessionCreationInFlight = YES;
    self.sessionCreationAttempts++;
    NSUInteger attempt = self.sessionCreationAttempts;
    [self logChat:[NSString stringWithFormat:@"session create start attempt=%lu", (unsigned long)attempt]];
    __weak typeof(self) weakSelf = self;
    [[self serverClient] createSessionWithTitle:nil agent:nil completion:^(NSDictionary *session, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.sessionCreationInFlight = NO;
        NSString *newID = [session[@"id"] isKindOfClass:[NSString class]] ? session[@"id"] : nil;
        if (error || !newID.length) {
            [strongSelf logChat:[NSString stringWithFormat:@"session create failed attempt=%lu error=%@", (unsigned long)attempt, error.localizedDescription ?: @"no session returned"]];
            if (attempt < 4) {
                NSTimeInterval delay = attempt == 1 ? 2.0 : (attempt == 2 ? 5.0 : 10.0);
                [strongSelf showErrorMessage:@"Could not start a chat. Retrying…"];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    __strong typeof(weakSelf) retrySelf = weakSelf;
                    if (!retrySelf) return;
                    if (![retrySelf sessionCreationPending]) return;
                    [retrySelf startSessionCreationIfNeeded];
                });
                return;
            }
            // Retries exhausted: keep the screen, give the
            // queued words back, and let a fresh send restart
            // creation. Nothing the user typed is lost.
            strongSelf.sessionCreationFailed = YES;
            strongSelf.sessionCreationAttempts = 0;
            if (strongSelf.queuedPromptText.length) {
                strongSelf.composer.text = strongSelf.queuedPromptText;
                [strongSelf textViewDidChange:strongSelf.composer];
                strongSelf.queuedPromptText = nil;
                strongSelf.queuedPromptFiles = nil;
            }
            strongSelf.waitingForReply = NO;
            [strongSelf updateSendButton];
            [strongSelf updateActivityFooter];
            [strongSelf rebuildDisplayItemsPreservingScroll:NO];
            [strongSelf showErrorMessage:@"Could not start a chat. Try again."];
            return;
        }
        strongSelf.sessionCreationFailed = NO;
        strongSelf.session = session;
        [strongSelf logChat:[NSString stringWithFormat:@"session created id=%@", newID]];
        NSString *title = session[@"title"];
        if ([title isKindOfClass:[NSString class]] && title.length) strongSelf.title = title;
        if (!strongSelf.desiredModelPending) {
            id model = session[@"model"];
            if ([model isKindOfClass:[NSDictionary class]]) {
                if ([model[@"id"] isKindOfClass:[NSString class]]) strongSelf.currentModelID = model[@"id"];
                if ([model[@"name"] isKindOfClass:[NSString class]]) strongSelf.currentModelName = model[@"name"];
                if ([model[@"providerID"] isKindOfClass:[NSString class]]) strongSelf.currentProviderID = model[@"providerID"];
                [strongSelf.modelChipButton setTitle:[strongSelf modelChipTitle] forState:UIControlStateNormal];
            }
        }
        strongSelf.serverClient.eventDelegate = strongSelf;
        [strongSelf.serverClient startEventStream];
        strongSelf.initialLoadDone = YES;
        [strongSelf reloadMessages];
        [strongSelf pollSessionStatus];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) pillSelf = weakSelf;
            [pillSelf refreshPills];
        });
        [strongSelf applyDesiredModelThenFlushQueue];
    }];
}

- (void)applyDesiredModelThenFlushQueue {
    if (!self.desiredModelPending || !self.currentModelID.length) {
        [self flushQueuedPrompt];
        return;
    }
    self.desiredModelPending = NO;
    __weak typeof(self) weakSelf = self;
    [[self serverClient] setModel:self.currentModelID providerID:self.currentProviderID ?: @"" forSession:self.sessionID completion:^(NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error) {
            [strongSelf logChat:[NSString stringWithFormat:@"desired model apply failed: %@", error.localizedDescription ?: @"unknown"]];
            [strongSelf showErrorMessage:@"Could not switch model."];
        } else {
            [strongSelf logChat:@"desired model applied"];
        }
        [strongSelf flushQueuedPrompt];
    }];
}

- (void)flushQueuedPrompt {
    if (!self.queuedPromptText.length) return;
    NSString *text = self.queuedPromptText;
    NSArray *files = self.queuedPromptFiles;
    self.queuedPromptText = nil;
    self.queuedPromptFiles = nil;
    // sendPromptText owns the waiting state from here.
    self.waitingForReply = NO;
    [self logChat:@"queued prompt sending (session ready)"];
    [self sendPromptText:text files:files];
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
    if ([self sessionCreationPending] || self.pillsFetchInFlight) return;
    self.pillsFetchInFlight = YES;
    // Todos and diff are independent: fetch in parallel, each
    // updates its own count as it lands.
    __block NSInteger remaining = 2;
    __weak typeof(self) weakSelf = self;
    void (^done)(void) = ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        remaining--;
        if (remaining <= 0) strongSelf.pillsFetchInFlight = NO;
        [strongSelf updatePills];
    };
    [[self serverClient] fetchTodosForSession:self.sessionID completion:^(NSArray *todos, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!error) {
            strongSelf.todosTotal = (todos ?: @[]).count;
            NSInteger doneCount = 0;
            for (NSDictionary *todo in todos ?: @[]) {
                if ([todo[@"status"] isEqualToString:@"completed"]) doneCount++;
            }
            strongSelf.todosDone = doneCount;
        }
        done();
    }];
    [[self serverClient] fetchDiffForSession:self.sessionID completion:^(NSArray *diff, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!error) strongSelf.diffFileCount = (diff ?: @[]).count;
        done();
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

- (BOOL)guardSessionReady {
    if (![self sessionCreationPending]) return YES;
    [self showErrorMessage:@"Still starting this chat."];
    [self startSessionCreationIfNeeded];
    return NO;
}

- (void)showTodos {
    if (![self guardSessionReady]) return;
    OCTodosViewController *vc = [[OCTodosViewController alloc] initWithSessionID:self.sessionID];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [self presentViewController:nav animated:YES completion:nil];
}

- (void)showChanges {
    if (![self guardSessionReady]) return;
    OCChangesViewController *vc = [[OCChangesViewController alloc] initWithSessionID:self.sessionID];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)showFiles {
    OCFilesViewController *vc = [[OCFilesViewController alloc] init];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)showTerminal {
    if (![self guardSessionReady]) return;
    OCTerminalViewController *vc = [[OCTerminalViewController alloc] initWithSessionID:self.sessionID];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)forkSession {
    if (![self guardSessionReady]) return;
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
    if (![self guardSessionReady]) return;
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

+ (long long)nowMs {
    return (long long)([[NSDate date] timeIntervalSince1970] * 1000);
}

// The server's own words for a failure. SessionError is
// {type, message, status?, response?: {body}}; the older
// shape is {name, data: {message, statusCode, responseBody}}.
// The message wins; a JSON response body is read before
// falling back, so the row names the failure either way.
+ (NSString *)errorTextFromErrorValue:(id)value fallback:(NSString *)fallback {
    if ([value isKindOfClass:[NSString class]] && ((NSString *)value).length) return value;
    if (![value isKindOfClass:[NSDictionary class]]) return fallback;
    NSDictionary *error = value;
    if ([error[@"message"] isKindOfClass:[NSString class]] && ((NSString *)error[@"message"]).length) return error[@"message"];
    id data = error[@"data"];
    if ([data isKindOfClass:[NSDictionary class]] && [data[@"message"] isKindOfClass:[NSString class]] && ((NSString *)data[@"message"]).length) return data[@"message"];
    NSString *body = nil;
    id response = error[@"response"];
    if ([response isKindOfClass:[NSDictionary class]] && [response[@"body"] isKindOfClass:[NSString class]]) body = response[@"body"];
    if (!body && [data isKindOfClass:[NSDictionary class]] && [data[@"responseBody"] isKindOfClass:[NSString class]]) body = data[@"responseBody"];
    if (body.length) {
        id parsed = [NSJSONSerialization JSONObjectWithData:[body dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            id inner = parsed[@"error"];
            if ([inner isKindOfClass:[NSDictionary class]] && [inner[@"message"] isKindOfClass:[NSString class]] && ((NSString *)inner[@"message"]).length) return inner[@"message"];
            if ([parsed[@"message"] isKindOfClass:[NSString class]] && ((NSString *)parsed[@"message"]).length) return parsed[@"message"];
        }
    }
    return fallback;
}

+ (NSNumber *)errorStatusFromErrorValue:(id)value {
    if (![value isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *error = value;
    if ([error[@"status"] isKindOfClass:[NSNumber class]]) return error[@"status"];
    if ([error[@"statusCode"] isKindOfClass:[NSNumber class]]) return error[@"statusCode"];
    id data = error[@"data"];
    if ([data isKindOfClass:[NSDictionary class]] && [data[@"statusCode"] isKindOfClass:[NSNumber class]]) return data[@"statusCode"];
    return nil;
}

// One log line for a failure: type, status and message. The
// response body stays out; it can carry provider payloads.
+ (NSString *)errorSummaryFromErrorValue:(id)value {
    if (!value) return @"none";
    if (![value isKindOfClass:[NSDictionary class]]) {
        NSString *text = [NSString stringWithFormat:@"%@", value];
        return text.length > 200 ? [text substringToIndex:200] : text;
    }
    NSDictionary *error = value;
    NSString *type = [error[@"type"] isKindOfClass:[NSString class]] ? error[@"type"]
        : ([error[@"name"] isKindOfClass:[NSString class]] ? error[@"name"] : @"");
    NSNumber *status = [OCChatViewController errorStatusFromErrorValue:value];
    NSString *message = [OCChatViewController errorTextFromErrorValue:value fallback:@""];
    message = [message stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    if (message.length > 160) message = [[message substringToIndex:160] stringByAppendingString:@"..."];
    return [NSString stringWithFormat:@"type=%@ status=%@ message=%@",
            type.length ? type : @"-", status ? status.stringValue : @"-", message.length ? message : @"-"];
}

// The error a message carries at the top level (assistant
// error, idle error, compaction error), or nil.
+ (id)errorValueFromMessage:(NSDictionary *)message {
    if (message[@"error"]) return message[@"error"];
    id info = message[@"info"];
    if ([info isKindOfClass:[NSDictionary class]] && info[@"error"]) return info[@"error"];
    return nil;
}

+ (NSString *)plainDetailForFinish:(NSString *)finish status:(NSNumber *)status {
    NSMutableArray *parts = [NSMutableArray array];
    if ([finish isEqualToString:@"content-filter"]) [parts addObject:@"The model stopped the reply."];
    else if ([finish isEqualToString:@"length"]) [parts addObject:@"The reply was cut off."];
    else if ([finish isEqualToString:@"error"] || [finish isEqualToString:@"unknown"]) [parts addObject:@"The model stopped before replying."];
    if (status) [parts addObject:[NSString stringWithFormat:@"Status %ld", (long)status.longLongValue]];
    return [parts componentsJoinedByString:@" "];
}

+ (NSDictionary *)errorItemWithText:(NSString *)text detail:(NSString *)detail messageID:(NSString *)messageID promptText:(NSString *)promptText {
    return @{@"kind": @"error", @"role": @"assistant", @"text": text ?: @"", @"detail": detail ?: @"", @"output": @"", @"model": @"", @"provider": @"", @"duration": @"", @"sentTime": @"", @"key": [NSString stringWithFormat:@"%@:error", messageID], @"promptText": promptText ?: @""};
}

// The row for an assistant turn that ended without an error
// payload: an error finish is an error row; a finished turn
// with no content at all is a No reply row. A turn still
// retrying (retry set, not completed) gets no row: the
// Working footer covers it until the server settles.
+ (NSDictionary *)finishItemForMessageID:(NSString *)messageID finish:(NSString *)finish completed:(BOOL)completed hasRetry:(BOOL)hasRetry addedContent:(BOOL)addedContent promptText:(NSString *)promptText {
    if (hasRetry && !completed) return nil;
    if ([finish isEqualToString:@"error"] || [finish isEqualToString:@"content-filter"] || [finish isEqualToString:@"unknown"]) {
        return [OCChatViewController errorItemWithText:addedContent ? @"The model did not finish the reply." : @"No reply from the model"
                                                detail:[OCChatViewController plainDetailForFinish:finish status:nil]
                                             messageID:messageID promptText:promptText];
    }
    if (addedContent) return nil;
    if ([finish isEqualToString:@"length"]) {
        return @{@"kind": @"noreply", @"role": @"assistant", @"text": @"No reply from the model", @"detail": @"The reply was cut off before any text arrived.", @"output": @"", @"model": @"", @"provider": @"", @"duration": @"", @"sentTime": @"", @"key": [NSString stringWithFormat:@"%@:noreply", messageID], @"promptText": promptText ?: @""};
    }
    if (completed && ([finish isEqualToString:@"stop"] || [finish isEqualToString:@"tool-calls"])) {
        return @{@"kind": @"noreply", @"role": @"assistant", @"text": @"No reply from the model", @"detail": @"", @"output": @"", @"model": @"", @"provider": @"", @"duration": @"", @"sentTime": @"", @"key": [NSString stringWithFormat:@"%@:noreply", messageID], @"promptText": promptText ?: @""};
    }
    return nil;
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
    // idle:      {type:"idle", outcome:"succeeded"|"failed"|"interrupted", error?}
    // assistant: finish:"stop"|"length"|"tool-calls"|"content-filter"|"error"|"unknown",
    //            error?: {type, message, status?}, retry?: {attempt, at, error}
    // ToolState statuses are streaming|running|completed|error. There
    // is no state.output in 2.3.0: completed/error output lives in
    // state.content, and a streaming state's input is a plain string.
    // A turn must never render as blank space: an assistant error,
    // a failed idle, or a failed compaction becomes an error row
    // with the server's message, and a turn that ends with no
    // assistant content and no error becomes a No reply row. Only
    // the plain succeeded marker after a real reply stays hidden.
    NSMutableArray *items = [NSMutableArray array];
    NSInteger messageIndex = 0;
    NSString *lastUserText = @"";
    BOOL errorShownSinceUser = NO;
    BOOL assistantContentSinceUser = NO;
    for (id raw in messages) {
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *message = raw;
        NSString *role = message[@"type"];
        if (![role isKindOfClass:[NSString class]]) role = @"assistant";
        NSString *messageID = message[@"id"];
        if (![messageID isKindOfClass:[NSString class]]) messageID = [NSString stringWithFormat:@"m%ld", (long)messageIndex];
        if ([role isEqualToString:@"idle"]) {
            NSString *outcome = [message[@"outcome"] isKindOfClass:[NSString class]] ? message[@"outcome"] : @"";
            id idleError = [OCChatViewController errorValueFromMessage:message];
            if ([outcome isEqualToString:@"failed"] || idleError) {
                // The assistant message usually carries the same
                // error; show it once per turn.
                if (!errorShownSinceUser) {
                    NSString *text = [OCChatViewController errorTextFromErrorValue:idleError fallback:@"The model did not finish the reply."];
                    NSString *detail = [OCChatViewController plainDetailForFinish:nil status:[OCChatViewController errorStatusFromErrorValue:idleError]];
                    [items addObject:[OCChatViewController errorItemWithText:text detail:detail messageID:messageID promptText:lastUserText]];
                    errorShownSinceUser = YES;
                }
            } else if (!assistantContentSinceUser && !errorShownSinceUser && lastUserText.length) {
                BOOL stopped = [outcome isEqualToString:@"interrupted"];
                [items addObject:@{@"kind": @"noreply", @"role": @"assistant", @"text": stopped ? @"Stopped" : @"No reply from the model", @"detail": stopped ? @"No reply from the model." : @"", @"output": @"", @"model": @"", @"provider": @"", @"duration": @"", @"sentTime": @"", @"key": [NSString stringWithFormat:@"%@:noreply", messageID], @"promptText": lastUserText}];
            }
            messageIndex++;
            continue;
        }
        if ([role isEqualToString:@"user"]) {
            // A new prompt starts a new turn for the rows below;
            // its text is what a Retry on those rows resends.
            NSString *userText = [message[@"text"] isKindOfClass:[NSString class]] ? message[@"text"] : @"";
            if (!userText.length && [message[@"content"] isKindOfClass:[NSArray class]]) {
                for (id partRaw in message[@"content"]) {
                    if ([partRaw isKindOfClass:[NSDictionary class]] && [partRaw[@"type"] isEqualToString:@"text"] && [partRaw[@"text"] isKindOfClass:[NSString class]]) { userText = partRaw[@"text"]; break; }
                }
            }
            lastUserText = userText;
            errorShownSinceUser = NO;
            assistantContentSinceUser = NO;
        }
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
        if ([role isEqualToString:@"compaction"]) {
            // A failed compaction has no summary to show; its
            // error is the row. A finished one falls through to
            // the summary text below.
            id compactionError = [OCChatViewController errorValueFromMessage:message];
            NSString *compactionStatus = [message[@"status"] isKindOfClass:[NSString class]] ? message[@"status"] : @"";
            if (compactionError || [compactionStatus isEqualToString:@"failed"]) {
                NSString *text = [OCChatViewController errorTextFromErrorValue:compactionError fallback:@"The chat could not be compacted."];
                NSString *detail = [OCChatViewController plainDetailForFinish:nil status:[OCChatViewController errorStatusFromErrorValue:compactionError]];
                [items addObject:[OCChatViewController errorItemWithText:text detail:detail messageID:messageID promptText:lastUserText]];
                errorShownSinceUser = YES;
                messageIndex++;
                continue;
            }
        }
        // An assistant message's own outcome, read before its
        // parts: the error and finish decide the row that
        // follows (or replaces) whatever the parts render.
        id messageError = [role isEqualToString:@"assistant"] ? [OCChatViewController errorValueFromMessage:message] : nil;
        NSString *finish = [message[@"finish"] isKindOfClass:[NSString class]] ? message[@"finish"] : @"";
        BOOL messageCompleted = [time isKindOfClass:[NSDictionary class]] && [time[@"completed"] isKindOfClass:[NSNumber class]];
        BOOL messageRetrying = [message[@"retry"] isKindOfClass:[NSDictionary class]];
        if (![parts isKindOfClass:[NSArray class]] || !parts.count) {
            NSString *text = message[@"text"];
            // A compaction message carries its summary instead of text.
            if (![text isKindOfClass:[NSString class]] && [role isEqualToString:@"compaction"]) text = message[@"summary"];
            BOOL addedContent = NO;
            if ([text isKindOfClass:[NSString class]] && text.length) {
                [items addObject:@{@"kind": @"text", @"role": role, @"text": text, @"detail": @"", @"output": @"", @"model": modelID, @"provider": providerID, @"duration": duration, @"sentTime": sentTime, @"key": [NSString stringWithFormat:@"%@:0", messageID]}];
                addedContent = YES;
            }
            if ([role isEqualToString:@"assistant"]) {
                if (addedContent) assistantContentSinceUser = YES;
                if (messageError && !errorShownSinceUser) {
                    NSString *errorText = [OCChatViewController errorTextFromErrorValue:messageError fallback:@"The model did not finish the reply."];
                    NSString *detail = [OCChatViewController plainDetailForFinish:finish status:[OCChatViewController errorStatusFromErrorValue:messageError]];
                    [items addObject:[OCChatViewController errorItemWithText:errorText detail:detail messageID:messageID promptText:lastUserText]];
                    errorShownSinceUser = YES;
                } else if (!errorShownSinceUser) {
                    NSDictionary *finishItem = [OCChatViewController finishItemForMessageID:messageID finish:finish completed:messageCompleted hasRetry:messageRetrying addedContent:addedContent promptText:lastUserText];
                    if (finishItem) {
                        [items addObject:finishItem];
                        if ([finishItem[@"kind"] isEqualToString:@"error"]) errorShownSinceUser = YES;
                    }
                }
            }
            messageIndex++;
            continue;
        }
        NSInteger partIndex = 0;
        BOOL addedContentInParts = NO;
        for (id partRaw in parts) {
            if (![partRaw isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *part = partRaw;
            NSString *type = part[@"type"];
            NSString *key = [NSString stringWithFormat:@"%@:%ld", messageID, (long)partIndex];
            if ([type isEqualToString:@"text"] && [part[@"text"] isKindOfClass:[NSString class]] && ((NSString *)part[@"text"]).length) {
                [items addObject:@{@"kind": @"text", @"role": role, @"text": part[@"text"], @"detail": @"", @"output": @"", @"model": modelID, @"provider": providerID, @"duration": duration, @"sentTime": sentTime, @"key": key}];
                addedContentInParts = YES;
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
                addedContentInParts = YES;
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
                addedContentInParts = YES;
            } else if ([type isEqualToString:@"error"]) {
                // An error part is the failure itself, inline
                // where the reply would have been.
                id partError = part[@"error"] ?: part;
                NSString *text = [OCChatViewController errorTextFromErrorValue:partError fallback:@"The model did not finish the reply."];
                NSString *detail = [OCChatViewController plainDetailForFinish:nil status:[OCChatViewController errorStatusFromErrorValue:partError]];
                [items addObject:[OCChatViewController errorItemWithText:text detail:detail messageID:key promptText:lastUserText]];
                errorShownSinceUser = YES;
            }
            partIndex++;
        }
        if ([role isEqualToString:@"assistant"]) {
            if (addedContentInParts) assistantContentSinceUser = YES;
            // The message-level outcome lands after its parts:
            // partial text first, then why it stopped.
            if (messageError && !errorShownSinceUser) {
                NSString *errorText = [OCChatViewController errorTextFromErrorValue:messageError fallback:@"The model did not finish the reply."];
                NSString *detail = [OCChatViewController plainDetailForFinish:finish status:[OCChatViewController errorStatusFromErrorValue:messageError]];
                [items addObject:[OCChatViewController errorItemWithText:errorText detail:detail messageID:messageID promptText:lastUserText]];
                errorShownSinceUser = YES;
            } else if (!errorShownSinceUser) {
                NSDictionary *finishItem = [OCChatViewController finishItemForMessageID:messageID finish:finish completed:messageCompleted hasRetry:messageRetrying addedContent:addedContentInParts promptText:lastUserText];
                if (finishItem) {
                    [items addObject:finishItem];
                    if ([finishItem[@"kind"] isEqualToString:@"error"]) errorShownSinceUser = YES;
                }
            }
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

// The safety net under displayItemsFromMessages: when this
// turn is known to have ended idle (polled busy state or a
// terminal event) but the fetched messages carry no idle
// marker, no assistant content and no error after the last
// prompt, the turn still gets its No reply row with Retry
// instead of blank space.
- (void)appendTurnOutcomeItemIfNeeded:(NSMutableArray *)items chronological:(NSArray *)chronological {
    if (self.waitingForReply || !self.turnEndedIdle) return;
    NSInteger lastUserIndex = -1;
    NSString *lastUserText = @"";
    for (NSInteger i = 0; i < (NSInteger)chronological.count; i++) {
        id raw = chronological[i];
        if ([raw isKindOfClass:[NSDictionary class]] && [raw[@"type"] isEqualToString:@"user"]) {
            lastUserIndex = i;
            lastUserText = [raw[@"text"] isKindOfClass:[NSString class]] ? raw[@"text"] : @"";
        }
    }
    if (lastUserIndex < 0) return;
    if (!lastUserText.length) lastUserText = [self latestUserTextFromMessages:chronological];
    if (!lastUserText.length) lastUserText = self.lastPromptText ?: @"";
    if (!lastUserText.length) return;
    for (NSInteger i = lastUserIndex + 1; i < (NSInteger)chronological.count; i++) {
        id raw = chronological[i];
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *message = raw;
        if ([self messageHasAssistantContent:message]) return;
        if ([OCChatViewController errorValueFromMessage:message]) return;
        NSString *finish = [message[@"finish"] isKindOfClass:[NSString class]] ? message[@"finish"] : @"";
        if ([finish isEqualToString:@"error"] || [finish isEqualToString:@"content-filter"] || [finish isEqualToString:@"unknown"] || [finish isEqualToString:@"length"]) return;
        if ([message[@"type"] isEqualToString:@"idle"]) return; // the idle row logic already ran
    }
    // displayItemsFromMessages may already have added the row.
    for (NSDictionary *item in [items reverseObjectEnumerator]) {
        NSString *kind = item[@"kind"];
        if ([kind isEqualToString:@"error"] || [kind isEqualToString:@"noreply"]) return;
        if ([kind isEqualToString:@"text"] && [item[@"role"] isEqualToString:@"user"]) break;
    }
    [items addObject:@{@"kind": @"noreply", @"role": @"assistant", @"text": self.userInterruptedTurn ? @"Stopped" : @"No reply from the model", @"detail": self.userInterruptedTurn ? @"No reply from the model." : @"", @"output": @"", @"model": @"", @"provider": @"", @"duration": @"", @"sentTime": @"", @"key": @"noreply:turn", @"promptText": lastUserText}];
}

- (void)reloadMessages {
    [self reloadMessagesWithCompletion:nil];
}

- (void)reloadMessagesWithCompletion:(nullable void (^)(NSError * _Nullable error))completion {
    if ([self sessionCreationPending]) {
        if (completion) completion([NSError errorWithDomain:@"OCChat" code:-2 userInfo:@{NSLocalizedDescriptionKey: @"Session still starting"}]);
        return;
    }
    // One message fetch at a time: a poll tick, an SSE event
    // and the final-fetch path share the running request and
    // every completion fires when it lands. The old code
    // stacked messages + permissions + forms + status on
    // every 2 s tick while the server was already behind.
    if (self.messagesFetchInFlight) {
        if (completion) [self.pendingMessageCompletions addObject:[completion copy]];
        return;
    }
    self.messagesFetchInFlight = YES;
    __weak typeof(self) weakSelf = self;
    // Only stick to the bottom if the user is already there: the
    // 2-second poll used to yank the thread back down on every
    // refresh while the user was reading an earlier message.
    BOOL wasNearBottom = [self isNearBottom];
    [[self serverClient] fetchMessagesForSession:self.sessionID completion:^(NSArray *messages, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) { if (completion) completion(error); return; }
        strongSelf.messagesFetchInFlight = NO;
        NSArray *pending = [strongSelf.pendingMessageCompletions copy];
        [strongSelf.pendingMessageCompletions removeAllObjects];
        if (error || !messages) {
            // A failed refresh is a normal state (engine down).
            // Keep the messages already on screen; the empty
            // thread explains itself instead of going blank.
            // Logged once per outage, not once per poll.
            strongSelf.loadError = YES;
            if (!strongSelf.messagesFetchFailing) {
                strongSelf.messagesFetchFailing = YES;
                [strongSelf logChat:[NSString stringWithFormat:@"message fetch failed: %@", error.localizedDescription ?: @"no messages returned"]];
            }
            [strongSelf notePollFailure];
            [strongSelf updateEmptyState];
            NSError *resultError = error ?: [NSError errorWithDomain:@"OCChat" code:-1 userInfo:@{NSLocalizedDescriptionKey: @"No messages returned"}];
            if (completion) completion(resultError);
            for (id block in pending) { void (^cb)(NSError *) = block; cb(resultError); }
            return;
        }
        if (strongSelf.messagesFetchFailing) {
            strongSelf.messagesFetchFailing = NO;
            [strongSelf logChat:@"message fetch recovered"];
        }
        [strongSelf notePollSuccess];
        strongSelf.loadError = NO;
        // The server returns messages newest first; the thread reads oldest first.
        strongSelf.lastMessages = messages;
        [strongSelf rebuildDisplayItemsPreservingScroll:wasNearBottom];
        [strongSelf noteAssistantStateFromMessages];
        // Permissions and forms follow a successful message
        // fetch instead of racing it on every tick.
        [strongSelf checkPermissions];
        [strongSelf checkForms];
        if (completion) completion(nil);
        for (id block in pending) { void (^cb)(NSError *) = block; cb(nil); }
    }];
}

- (void)notePollFailure {
    NSTimeInterval next = MIN(16.0, MAX(2.0, self.pollInterval * 2.0));
    if (next == self.pollInterval) return;
    self.pollInterval = next;
    [self logChat:[NSString stringWithFormat:@"poll backoff interval=%.0fs", next]];
    if (self.pollTimer) [self reschedulePollTimer];
}

- (void)notePollSuccess {
    if (self.pollInterval == 2.0) return;
    self.pollInterval = 2.0;
    if (self.pollTimer) [self reschedulePollTimer];
}

- (void)reschedulePollTimer {
    [self.pollTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.pollTimer = [NSTimer scheduledTimerWithTimeInterval:self.pollInterval repeats:YES block:^(NSTimer * _Nonnull timer) {
        (void)timer;
        [weakSelf pollTick];
    }];
}

- (void)pollTick {
    // Skip the tick while a fetch is still running: a slow
    // server gets one request at a time, not a pile.
    if (self.messagesFetchInFlight || self.statusFetchInFlight) return;
    [self reloadMessages];
    [self pollSessionStatus];
}

- (void)logChat:(NSString *)line {
    // Flushed to the engine log at once, so the next device
    // log names what the chat did: prompt sent, busy and idle
    // transitions, failures, poll stop reasons. Session and
    // model ids and error summaries only; never the prompt
    // text, the password, or a provider response body.
    [[OCEngine shared] appendEngineLogSync:[NSString stringWithFormat:@"Chat: %@", line]];
}

- (BOOL)messageHasAssistantContent:(NSDictionary *)message {
    if (![message[@"type"] isEqualToString:@"assistant"]) return NO;
    if ([message[@"text"] isKindOfClass:[NSString class]] && ((NSString *)message[@"text"]).length) return YES;
    id parts = message[@"content"];
    if ([parts isKindOfClass:[NSArray class]]) {
        for (id partRaw in parts) {
            if (![partRaw isKindOfClass:[NSDictionary class]]) continue;
            NSString *type = partRaw[@"type"];
            if ([type isEqualToString:@"tool"] || [type isEqualToString:@"reasoning"]) return YES;
            if ([type isEqualToString:@"text"] && [partRaw[@"text"] isKindOfClass:[NSString class]] && ((NSString *)partRaw[@"text"]).length) return YES;
        }
    }
    return NO;
}

- (NSString *)latestUserTextFromMessages:(NSArray *)chronological {
    for (NSDictionary *message in [chronological reverseObjectEnumerator]) {
        if (![message isKindOfClass:[NSDictionary class]]) continue;
        if (![message[@"type"] isEqualToString:@"user"]) continue;
        if ([message[@"text"] isKindOfClass:[NSString class]] && ((NSString *)message[@"text"]).length) return message[@"text"];
        id parts = message[@"content"];
        if ([parts isKindOfClass:[NSArray class]]) {
            for (id partRaw in parts) {
                if ([partRaw isKindOfClass:[NSDictionary class]] && [partRaw[@"type"] isEqualToString:@"text"] && [partRaw[@"text"] isKindOfClass:[NSString class]]) return partRaw[@"text"];
            }
        }
        return @"";
    }
    return @"";
}

- (BOOL)hasTerminalAssistantAfterLastUser {
    NSArray *chronological = [[(self.lastMessages ?: @[]) reverseObjectEnumerator] allObjects];
    NSInteger lastUserIndex = -1;
    for (NSInteger i = 0; i < (NSInteger)chronological.count; i++) {
        id raw = chronological[i];
        if ([raw isKindOfClass:[NSDictionary class]] && [raw[@"type"] isEqualToString:@"user"]) lastUserIndex = i;
    }
    if (lastUserIndex < 0) return NO;
    for (NSInteger i = lastUserIndex + 1; i < (NSInteger)chronological.count; i++) {
        id raw = chronological[i];
        if (![raw isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *message = raw;
        if ([message[@"type"] isEqualToString:@"idle"]) return YES;
        if (![message[@"type"] isEqualToString:@"assistant"]) continue;
        id time = message[@"time"];
        if ([time isKindOfClass:[NSDictionary class]] && [time[@"completed"] isKindOfClass:[NSNumber class]]) return YES;
        if ([message[@"finish"] isKindOfClass:[NSString class]] && ((NSString *)message[@"finish"]).length) return YES;
    }
    return NO;
}

// What the newest assistant message says about the turn: a
// scheduled retry means the server is in provider backoff and
// still busy, so Working stays up and the retry is logged
// once per attempt. Otherwise, when no turn is being waited
// on, ask the server whether the session is busy (opening a
// chat mid-turn, or an SSE-only refresh).
- (void)noteAssistantStateFromMessages {
    NSArray *chronological = [[(self.lastMessages ?: @[]) reverseObjectEnumerator] allObjects];
    NSDictionary *assistant = nil;
    for (NSDictionary *message in [chronological reverseObjectEnumerator]) {
        if ([message isKindOfClass:[NSDictionary class]] && [message[@"type"] isEqualToString:@"assistant"]) { assistant = message; break; }
    }
    id retry = assistant[@"retry"];
    if ([retry isKindOfClass:[NSDictionary class]]) {
        NSNumber *attempt = [retry[@"attempt"] isKindOfClass:[NSNumber class]] ? retry[@"attempt"] : nil;
        NSNumber *at = [retry[@"at"] isKindOfClass:[NSNumber class]] ? retry[@"at"] : nil;
        NSString *key = [NSString stringWithFormat:@"%@:%@", [assistant[@"id"] isKindOfClass:[NSString class]] ? assistant[@"id"] : @"assistant", attempt ? attempt.stringValue : @"-"];
        if (![key isEqualToString:self.lastLoggedRetryKey]) {
            self.lastLoggedRetryKey = key;
            [self logChat:[NSString stringWithFormat:@"model retry scheduled attempt=%@ at=%@ error=%@",
                           attempt ? attempt.stringValue : @"-", at ? at.stringValue : @"-",
                           [OCChatViewController errorSummaryFromErrorValue:retry[@"error"]]]];
        }
        self.sawBusyForTurn = YES;
        self.turnEndedIdle = NO;
        if (!self.waitingForReply) [self startPollingWithReason:@"retry"];
        return;
    }
    if (!self.waitingForReply) [self pollSessionStatus];
}

// The turn's final word, after the last message fetch: log
// the outcome with the assistant finish and error, banner a
// failure once, and pull the guest diagnostics so the serve
// log tail from the failure moment is in the engine log.
- (void)evaluateTurnOutcomeWithReason:(NSString *)reason {
    NSArray *chronological = [[(self.lastMessages ?: @[]) reverseObjectEnumerator] allObjects];
    NSInteger lastUserIndex = -1;
    for (NSInteger i = 0; i < (NSInteger)chronological.count; i++) {
        id raw = chronological[i];
        if ([raw isKindOfClass:[NSDictionary class]] && [raw[@"type"] isEqualToString:@"user"]) lastUserIndex = i;
    }
    NSString *finish = @"";
    NSString *outcome = self.lastSessionOutcome ?: @"";
    id errorValue = nil;
    BOOL assistantContent = NO;
    if (lastUserIndex >= 0) {
        for (NSInteger i = lastUserIndex + 1; i < (NSInteger)chronological.count; i++) {
            id raw = chronological[i];
            if (![raw isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *message = raw;
            if ([message[@"type"] isEqualToString:@"idle"] && [message[@"outcome"] isKindOfClass:[NSString class]]) outcome = message[@"outcome"];
            if (!errorValue) errorValue = [OCChatViewController errorValueFromMessage:message];
            if ([message[@"type"] isEqualToString:@"assistant"]) {
                if ([message[@"finish"] isKindOfClass:[NSString class]]) finish = message[@"finish"];
                if ([self messageHasAssistantContent:message]) assistantContent = YES;
            }
        }
    }
    [self logChat:[NSString stringWithFormat:@"turn ended reason=%@ outcome=%@ finish=%@ error=%@",
                   reason, outcome.length ? outcome : @"-", finish.length ? finish : @"-",
                   [OCChatViewController errorSummaryFromErrorValue:errorValue]]];
    if (errorValue) {
        NSString *text = [OCChatViewController errorTextFromErrorValue:errorValue fallback:@"The model did not finish the reply."];
        [self bannerErrorText:text key:[OCChatViewController errorSummaryFromErrorValue:errorValue]];
        [[OCEngine shared] fetchGuestDiagnosticsNow];
    } else if (lastUserIndex >= 0 && !assistantContent) {
        [[OCEngine shared] fetchGuestDiagnosticsNow];
    }
}

- (void)bannerErrorText:(NSString *)text key:(NSString *)key {
    if (!text.length) return;
    if ([key isEqualToString:self.lastBanneredErrorKey]) return;
    self.lastBanneredErrorKey = key;
    [self showErrorMessage:text];
}

// One rebuild from the last fetched messages plus the current
// pending permissions. Both reloadMessages and checkPermissions
// funnel here, so neither calls the other.
- (void)rebuildDisplayItemsPreservingScroll:(BOOL)wasNearBottom {
    NSArray *chronological = [[(self.lastMessages ?: @[]) reverseObjectEnumerator] allObjects];
    NSMutableArray *items = [[OCChatViewController displayItemsFromMessages:chronological] mutableCopy];
    if (self.queuedPromptText.length) {
        // The queued send shows as the user's bubble right
        // away; the server copy replaces it when the prompt
        // actually goes out.
        [items addObject:@{@"kind": @"text", @"role": @"user", @"text": self.queuedPromptText, @"detail": @"", @"output": @"", @"model": @"", @"provider": @"", @"duration": @"", @"sentTime": @"", @"key": @"queued:prompt"}];
    }
    [self appendTurnOutcomeItemIfNeeded:items chronological:chronological];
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
    if ([self sessionCreationPending] || self.permissionsFetchInFlight) return;
    self.permissionsFetchInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [[self serverClient] fetchPermissionsForSession:self.sessionID completion:^(NSArray *requests, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.permissionsFetchInFlight = NO;
        if (error) return;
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
    if ([self sessionCreationPending] || self.formsFetchInFlight) return;
    self.formsFetchInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [[self serverClient] fetchFormsForSession:self.sessionID completion:^(NSArray *forms, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.formsFetchInFlight = NO;
        if (error) return;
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
    titleLabel.text = self.sessionCreationFailed ? @"Could not start this chat." : (self.loadError ? @"Could not load this chat." : @"How can I help?");
    titleLabel.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold];
    titleLabel.textColor = [OCTheme textStrong];
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [wrap addSubview:titleLabel];
    UILabel *subLabel = [[UILabel alloc] init];
    subLabel.text = self.sessionCreationFailed ? @"Tap here to retry." : (self.loadError ? @"Start the engine, then tap here to retry." : @"Ask anything — the agent runs on this device.");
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
    if (self.loadError || self.sessionCreationFailed) {
        wrap.userInteractionEnabled = YES;
        UITapGestureRecognizer *retryTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(retryLoadTapped)];
        [wrap addGestureRecognizer:retryTap];
    }
    self.tableView.backgroundView = wrap;
}

- (void)retryLoadTapped {
    if ([self sessionCreationPending]) {
        self.sessionCreationFailed = NO;
        self.sessionCreationAttempts = 0;
        [self updateEmptyState];
        [self startSessionCreationIfNeeded];
        return;
    }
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
    [self startPollingWithReason:@"unspecified"];
}

// Working follows the server's busy state: polling starts
// when a prompt goes out, when the server reports busy, or
// when a retry is scheduled, and it stops only after a
// terminal idle for this turn plus a final message fetch
// (finishTurnWithReason). The 2 s tick refetches messages
// and the session's busy/idle clock, so provider retry and
// backoff keep the Working row up the whole time.
- (void)startPollingWithReason:(NSString *)reason {
    if (self.waitingForReply && self.pollTimer) {
        [self updateSendButton];
        [self updateActivityFooter];
        return;
    }
    [self.pollTimer invalidate];
    self.waitingForReply = YES;
    [OCServerClient setTurnActive:YES];
    [self updateSendButton];
    [self updateActivityFooter];
    [self logChat:[NSString stringWithFormat:@"poll started reason=%@", reason]];
    [self reschedulePollTimer];
}

- (void)stopPolling {
    [self stopPollingWithReason:@"unspecified"];
}

- (void)stopPollingWithReason:(NSString *)reason {
    BOOL wasWaiting = self.waitingForReply;
    [self.pollTimer invalidate];
    self.pollTimer = nil;
    self.waitingForReply = NO;
    [OCServerClient setTurnActive:NO];
    self.pollInterval = 2.0;
    [self updateSendButton];
    [self updateActivityFooter];
    [self refreshPills];
    if (wasWaiting) [self logChat:[NSString stringWithFormat:@"poll stopped reason=%@", reason]];
}

// A turn ends here, never by quietly dropping the timer:
// mark the turn idle, fetch the final message state, log and
// banner the outcome, then stop. If the final fetch fails
// the turn stays in Working and the next poll retries.
- (void)finishTurnWithReason:(NSString *)reason {
    if (self.finishingTurn) return;
    if (!self.waitingForReply && !self.turnEndedIdle) {
        // A terminal event for a turn nobody is waiting on:
        // refresh; the outcome rows render from the messages.
        [self reloadMessages];
        return;
    }
    self.finishingTurn = YES;
    self.turnEndedIdle = YES;
    [self logChat:[NSString stringWithFormat:@"turn finishing reason=%@", reason]];
    __weak typeof(self) weakSelf = self;
    [self reloadMessagesWithCompletion:^(NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.finishingTurn = NO;
        if (error) {
            [strongSelf logChat:[NSString stringWithFormat:@"final message fetch failed: %@; still working", error.localizedDescription ?: @"unknown"]];
            strongSelf.turnEndedIdle = NO;
            if (!strongSelf.pollTimer) [strongSelf startPollingWithReason:@"final-fetch-retry"];
            return;
        }
        [strongSelf evaluateTurnOutcomeWithReason:reason];
        [strongSelf stopPollingWithReason:reason];
    }];
}

// The server's busy clock: time.busy is the start of the
// most recent execution and time.idle the end of the most
// recent finished one, so busy > idle means running. A turn
// is terminal only when idle has caught up AND the idle
// belongs to this turn: the execution was seen busy, or its
// busy/idle stamps fall at or after the prompt went out, or
// the messages already carry a finished assistant. The old
// check stopped on the previous turn's idle >= busy before
// this turn's execution had started, which is how a turn
// could end with no Working row, no reply and no error.
- (void)pollSessionStatus {
    if ([self sessionCreationPending] || self.statusFetchInFlight) return;
    self.statusFetchInFlight = YES;
    __weak typeof(self) weakSelf = self;
    [[self serverClient] fetchSession:self.sessionID completion:^(NSDictionary *session, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.statusFetchInFlight = NO;
        if (error || !session) {
            if (!strongSelf.statusFetchFailing) {
                strongSelf.statusFetchFailing = YES;
                [strongSelf logChat:[NSString stringWithFormat:@"session status fetch failed: %@", error.localizedDescription ?: @"no session returned"]];
            }
            [strongSelf notePollFailure];
            return;
        }
        if (strongSelf.statusFetchFailing) {
            strongSelf.statusFetchFailing = NO;
            [strongSelf logChat:@"session status fetch recovered"];
        }
        [strongSelf notePollSuccess];
        NSDictionary *time = session[@"time"];
        if (![time isKindOfClass:[NSDictionary class]]) return;
        NSNumber *busyNum = time[@"busy"];
        NSNumber *idleNum = time[@"idle"];
        if (![busyNum isKindOfClass:[NSNumber class]] || ![idleNum isKindOfClass:[NSNumber class]]) return;
        long long busy = busyNum.longLongValue;
        long long idle = idleNum.longLongValue;
        if ([session[@"outcome"] isKindOfClass:[NSString class]]) strongSelf.lastSessionOutcome = session[@"outcome"];
        BOOL busyNow = busy > idle;
        if (busyNow && busy != strongSelf.lastSessionBusyMs)
            [strongSelf logChat:[NSString stringWithFormat:@"session busy busy=%lld idle=%lld", busy, idle]];
        if (!busyNow && idle > 0 && idle != strongSelf.lastSessionIdleMs)
            [strongSelf logChat:[NSString stringWithFormat:@"session idle busy=%lld idle=%lld outcome=%@", busy, idle, strongSelf.lastSessionOutcome.length ? strongSelf.lastSessionOutcome : @"-"]];
        strongSelf.lastSessionBusyMs = busy;
        strongSelf.lastSessionIdleMs = idle;
        if (busyNow) {
            strongSelf.sawBusyForTurn = YES;
            strongSelf.turnEndedIdle = NO;
            strongSelf.loggedWaitingForStart = NO;
            if (!strongSelf.waitingForReply) [strongSelf startPollingWithReason:@"session-busy"];
            return;
        }
        if (!strongSelf.waitingForReply) {
            // Settled with nobody waiting: if the messages end
            // in a finished turn, let the outcome rows show.
            if (idle > 0 && idle >= busy && [strongSelf hasTerminalAssistantAfterLastUser] && !strongSelf.turnEndedIdle) {
                strongSelf.turnEndedIdle = YES;
                [strongSelf rebuildDisplayItemsPreservingScroll:[strongSelf isNearBottom]];
            }
            return;
        }
        BOOL terminalForTurn = idle > 0 && idle >= busy &&
            (strongSelf.sawBusyForTurn || busy >= strongSelf.turnStartedAtMs || idle > strongSelf.turnStartedAtMs ||
             [strongSelf hasTerminalAssistantAfterLastUser]);
        if (terminalForTurn) {
            [strongSelf finishTurnWithReason:@"idle"];
            return;
        }
        // Idle still holds the previous turn's end: this
        // turn's execution has not started yet. Keep Working
        // up; only a long no-start counts as a failure.
        if (!strongSelf.loggedWaitingForStart) {
            strongSelf.loggedWaitingForStart = YES;
            [strongSelf logChat:[NSString stringWithFormat:@"waiting for execution start busy=%lld idle=%lld turnStart=%lld", busy, idle, strongSelf.turnStartedAtMs]];
        }
        if (!strongSelf.sawBusyForTurn && strongSelf.turnStartedAtMs > 0 &&
            [OCChatViewController nowMs] - strongSelf.turnStartedAtMs > 180000) {
            [strongSelf logChat:@"execution never started within 180s"];
            [strongSelf finishTurnWithReason:@"no-execution-start"];
        }
    }];
}

#pragma mark - Send / stop

- (void)sendPromptText:(NSString *)text {
    [self sendPromptText:text files:nil];
}

- (void)sendPromptText:(NSString *)text files:(nullable NSArray *)files {
    if (!text.length) return;
    if ([self sessionCreationPending]) {
        // The session ID has not landed yet: queue the prompt,
        // show the bubble and the Working state, and send on
        // arrival. A second send while queued keeps its text
        // in the composer (sendTapped routes here only when
        // not waiting; the queue sets waiting, so the next
        // tap is Stop, which cancels the queue).
        if (self.queuedPromptText.length) {
            [self showErrorMessage:@"Still starting this chat."];
            return;
        }
        self.queuedPromptText = text;
        self.queuedPromptFiles = files;
        self.lastPromptText = text;
        self.lastPromptFiles = files;
        self.waitingForReply = YES;
        [OCServerClient setTurnActive:YES];
        [self updateSendButton];
        [self updateActivityFooter];
        [self rebuildDisplayItemsPreservingScroll:YES];
        [self logChat:[NSString stringWithFormat:@"prompt queued (session creating) chars=%lu files=%lu", (unsigned long)text.length, (unsigned long)files.count]];
        if (self.sessionCreationFailed) {
            self.sessionCreationFailed = NO;
            self.sessionCreationAttempts = 0;
        }
        [self startSessionCreationIfNeeded];
        return;
    }
    if (self.waitingForReply) {
        // Never stack a prompt silently behind a running
        // turn: the stop square and the Working row already
        // say busy, the composer keeps its text, and the
        // banner says why nothing was sent.
        [self logChat:@"send blocked while busy"];
        [self showErrorMessage:@"Still working on the last message."];
        return;
    }
    self.turnStartedAtMs = [OCChatViewController nowMs];
    self.sawBusyForTurn = NO;
    self.turnEndedIdle = NO;
    self.userInterruptedTurn = NO;
    self.loggedWaitingForStart = NO;
    self.lastBanneredErrorKey = nil;
    self.lastLoggedRetryKey = nil;
    self.lastPromptText = text;
    self.lastPromptFiles = files;
    [self logChat:[NSString stringWithFormat:@"prompt sent session=%@ model=%@ provider=%@ chars=%lu files=%lu",
                   self.sessionID ?: @"-",
                   self.currentModelID.length ? self.currentModelID : @"-",
                   self.currentProviderID.length ? self.currentProviderID : @"-",
                   (unsigned long)text.length, (unsigned long)files.count]];
    [self startPollingWithReason:@"prompt-sent"];
    __weak typeof(self) weakSelf = self;
    [[self serverClient] sendPrompt:text files:files.count ? files : nil toSession:self.sessionID statusCompletion:^(NSDictionary * _Nullable message, NSInteger status, NSError * _Nullable error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error) {
            // 2.3.0's prompt endpoint admits the input and
            // schedules execution; it does not wait for the
            // turn. A client timeout therefore does not mean
            // the turn failed: on 2026-12-02 the session hit
            // idle outcome=failed at 14:34:32 while the POST
            // itself timed out at 14:34:55, and the old code
            // stopped polling on the HTTP error. Reconcile
            // from session status/messages first.
            [strongSelf logChat:[NSString stringWithFormat:@"prompt transport uncertain http=%ld error=%@; reconciling", (long)status, error.localizedDescription ?: @"unknown"]];
            [strongSelf reconcilePromptTransportWithText:text files:files status:status error:error attempt:1];
            return;
        }
        NSString *messageID = [message[@"id"] isKindOfClass:[NSString class]] ? message[@"id"] : @"-";
        [strongSelf logChat:[NSString stringWithFormat:@"prompt accepted http=%ld message=%@", (long)status, messageID]];
        if (files.count) {
            [strongSelf.pendingAttachments removeObjectsInArray:files];
            [strongSelf updateAttachmentsStrip];
        }
        [strongSelf reloadMessages];
        [strongSelf pollSessionStatus];
    }];
}

// After a prompt POST error, decide from the server's own
// state whether the prompt landed: the user message is in
// the thread, or the busy clock shows this turn executed.
// Only when neither holds after a few checks is the send
// treated as failed.
- (void)reconcilePromptTransportWithText:(NSString *)text files:(nullable NSArray *)files status:(NSInteger)status error:(NSError *)error attempt:(NSUInteger)attempt {
    __weak typeof(self) weakSelf = self;
    [self reloadMessagesWithCompletion:^(NSError * _Nullable fetchError) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        (void)fetchError;
        [strongSelf pollSessionStatus];
        BOOL admitted = [strongSelf promptAppearsAdmittedForText:text];
        if (admitted) {
            [strongSelf logChat:[NSString stringWithFormat:@"prompt reconciled as accepted http=%ld attempt=%lu", (long)status, (unsigned long)attempt]];
            if (files.count) {
                [strongSelf.pendingAttachments removeObjectsInArray:files];
                [strongSelf updateAttachmentsStrip];
            }
            if (!strongSelf.pollTimer) [strongSelf startPollingWithReason:@"prompt-reconciled"];
            return;
        }
        if (attempt < 3) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) retrySelf = weakSelf;
                if (!retrySelf) return;
                [retrySelf reconcilePromptTransportWithText:text files:files status:status error:error attempt:attempt + 1];
            });
            return;
        }
        [strongSelf logChat:[NSString stringWithFormat:@"prompt not admitted after reconciliation http=%ld", (long)status]];
        [strongSelf stopPollingWithReason:@"prompt-not-admitted"];
        [strongSelf showError:error];
        if (!strongSelf.composer.text.length) {
            strongSelf.composer.text = text;
            [strongSelf textViewDidChange:strongSelf.composer];
        }
    }];
}

- (BOOL)promptAppearsAdmittedForText:(NSString *)text {
    NSArray *chronological = [[(self.lastMessages ?: @[]) reverseObjectEnumerator] allObjects];
    NSString *latestUser = [self latestUserTextFromMessages:chronological];
    if (latestUser.length && [latestUser isEqualToString:text]) return YES;
    if (self.sawBusyForTurn) return YES;
    if (self.turnStartedAtMs > 0 && (self.lastSessionBusyMs >= self.turnStartedAtMs || self.lastSessionIdleMs > self.turnStartedAtMs)) return YES;
    if ([self hasTerminalAssistantAfterLastUser]) return YES;
    return NO;
}

- (void)retryLastPrompt:(UIButton *)sender {
    NSInteger row = sender.tag;
    NSString *prompt = nil;
    if (row >= 0 && row < (NSInteger)self.displayItems.count) {
        id promptText = self.displayItems[row][@"promptText"];
        if ([promptText isKindOfClass:[NSString class]] && ((NSString *)promptText).length) prompt = promptText;
    }
    if (!prompt.length) prompt = self.lastPromptText;
    if (!prompt.length) prompt = [self latestUserTextFromMessages:[[(self.lastMessages ?: @[]) reverseObjectEnumerator] allObjects]];
    if (!prompt.length) return;
    [self logChat:[NSString stringWithFormat:@"retry tapped chars=%lu", (unsigned long)prompt.length]];
    NSArray *files = [prompt isEqualToString:self.lastPromptText] ? self.lastPromptFiles : nil;
    [self sendPromptText:prompt files:files];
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
    if ([self sessionCreationPending]) {
        // Stop while the session is still starting cancels
        // the queued prompt and gives the words back.
        if (self.queuedPromptText.length) {
            self.composer.text = self.queuedPromptText;
            [self textViewDidChange:self.composer];
            self.queuedPromptText = nil;
            self.queuedPromptFiles = nil;
            self.waitingForReply = NO;
            [OCServerClient setTurnActive:NO];
            [self updateSendButton];
            [self updateActivityFooter];
            [self rebuildDisplayItemsPreservingScroll:NO];
            [self logChat:@"queued prompt cancelled"];
        }
        return;
    }
    self.userInterruptedTurn = YES;
    [self logChat:@"stop requested"];
    __weak typeof(self) weakSelf = self;
    [[self serverClient] interruptSession:self.sessionID completion:^(NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (error) [strongSelf logChat:[NSString stringWithFormat:@"stop failed: %@", error.localizedDescription ?: @"unknown"]];
        // The interrupted turn still ends through the final
        // fetch, so a stop with no reply shows its Stopped
        // row instead of silence.
        [strongSelf finishTurnWithReason:@"user-stop"];
    }];
}

- (void)showError:(NSError *)error {
    [self showErrorMessage:error.localizedDescription ?: @"Something went wrong."];
}

- (void)showErrorMessage:(NSString *)message {
    // Inline, not modal: a short reason at the top of the thread
    // that fades away on its own. A failed send or model pick is a
    // normal state (the engine is not running), not something to
    // block the whole screen with an OK button for.
    if (!message.length) message = @"Something went wrong.";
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
        if ([strongSelf sessionCreationPending]) strongSelf.desiredModelPending = YES;
        [strongSelf.modelChipButton setTitle:[strongSelf modelChipTitle] forState:UIControlStateNormal];
    };
    picker.dismissHandler = ^{
        [weakSelf dismissViewControllerAnimated:YES completion:nil];
    };
    // A compact glass card above the composer, like the + attach
    // card — not a full-screen sheet. It sizes flexibly from
    // the model list (width from the longest name, height from
    // the row count, capped by the card with scrolling inside);
    // its bottom sits 8 pt above the composer.
    [self.view layoutIfNeeded];
    OCGlassCardViewController *card = [[OCGlassCardViewController alloc] initWithContentViewController:picker
                                                                                            anchorView:self.composerPill
                                                                                         anchorSpacing:8];
    [self presentViewController:card animated:YES completion:nil];
}

#pragma mark - Attach

// The + button's attach card: a glass card sized from its rows,
// its bottom 8 pt above the composer pill. The card picks the
// action; the pickers run from here once the card is dismissed.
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
    // The 2.3.0 envelope is {id, created, type, data: {...}};
    // some frames wrap the event in payload or a sync envelope.
    // Unwrap to the real type and data, then act on the
    // lifecycle: started and retry events hold Working up,
    // failed events banner the server's message, and terminal
    // events end the turn through the final fetch. Reading
    // only the type and reloading is what let a provider
    // failure pass without a word.
    NSDictionary *payload = [event[@"payload"] isKindOfClass:[NSDictionary class]] ? event[@"payload"] : nil;
    NSString *type = [payload[@"type"] isKindOfClass:[NSString class]] ? payload[@"type"] : event[@"type"];
    if (![type isKindOfClass:[NSString class]]) return;
    NSDictionary *data = [event[@"data"] isKindOfClass:[NSDictionary class]] ? event[@"data"] : nil;
    if (!data && [payload[@"data"] isKindOfClass:[NSDictionary class]]) data = payload[@"data"];
    if (!data && [payload[@"properties"] isKindOfClass:[NSDictionary class]]) data = payload[@"properties"];
    if ([type isEqualToString:@"sync"]) {
        NSDictionary *inner = [payload[@"syncEvent"] isKindOfClass:[NSDictionary class]] ? payload[@"syncEvent"]
            : ([data[@"syncEvent"] isKindOfClass:[NSDictionary class]] ? data[@"syncEvent"] : nil);
        if ([inner[@"type"] isKindOfClass:[NSString class]]) {
            type = inner[@"type"];
            data = [inner[@"data"] isKindOfClass:[NSDictionary class]] ? inner[@"data"] : inner;
        }
    }
    if (!data) data = @{};
    if ([type isEqualToString:@"server.connected"]) {
        [self logChat:@"event stream connected"];
        return;
    }
    NSString *eventSessionID = [data[@"sessionID"] isKindOfClass:[NSString class]] ? data[@"sessionID"] : nil;
    if (eventSessionID.length && self.sessionID.length && ![eventSessionID isEqualToString:self.sessionID]) return;

    if ([type isEqualToString:@"session.execution.started"] || [type isEqualToString:@"session.step.started"] ||
        [type isEqualToString:@"session.text.started"] || [type isEqualToString:@"session.reasoning.started"] ||
        [type isEqualToString:@"session.tool.called"] || [type isEqualToString:@"session.tool.input.started"] ||
        [type isEqualToString:@"session.shell.started"] || [type isEqualToString:@"session.compaction.started"] ||
        [type isEqualToString:@"session.inbox.enqueued"] || [type isEqualToString:@"session.inbox.delivered"]) {
        self.sawBusyForTurn = YES;
        self.turnEndedIdle = NO;
        if (!self.waitingForReply && self.turnStartedAtMs > 0) [self startPollingWithReason:@"event-busy"];
        [self scheduleEventReload];
        return;
    }
    if ([type isEqualToString:@"session.retry.scheduled"]) {
        NSNumber *attempt = [data[@"attempt"] isKindOfClass:[NSNumber class]] ? data[@"attempt"] : nil;
        NSNumber *at = [data[@"at"] isKindOfClass:[NSNumber class]] ? data[@"at"] : nil;
        [self logChat:[NSString stringWithFormat:@"model retry scheduled attempt=%@ at=%@ error=%@",
                       attempt ? attempt.stringValue : @"-", at ? at.stringValue : @"-",
                       [OCChatViewController errorSummaryFromErrorValue:data[@"error"]]]];
        self.sawBusyForTurn = YES;
        self.turnEndedIdle = NO;
        if (!self.waitingForReply) [self startPollingWithReason:@"retry"];
        [self scheduleEventReload];
        return;
    }
    if ([type isEqualToString:@"session.step.failed"]) {
        [self logChat:[NSString stringWithFormat:@"step failed %@", [OCChatViewController errorSummaryFromErrorValue:data[@"error"]]]];
        NSString *text = [OCChatViewController errorTextFromErrorValue:data[@"error"] fallback:@"The model did not finish the reply."];
        [self bannerErrorText:text key:[OCChatViewController errorSummaryFromErrorValue:data[@"error"]]];
        [self scheduleEventReload];
        return;
    }
    if ([type isEqualToString:@"session.execution.failed"]) {
        [self logChat:[NSString stringWithFormat:@"execution failed %@", [OCChatViewController errorSummaryFromErrorValue:data[@"error"]]]];
        NSString *text = [OCChatViewController errorTextFromErrorValue:data[@"error"] fallback:@"The model did not finish the reply."];
        [self bannerErrorText:text key:[OCChatViewController errorSummaryFromErrorValue:data[@"error"]]];
        [self finishTurnWithReason:@"execution-failed"];
        return;
    }
    if ([type isEqualToString:@"session.execution.succeeded"]) {
        [self finishTurnWithReason:@"execution-succeeded"];
        return;
    }
    if ([type isEqualToString:@"session.execution.interrupted"]) {
        NSString *reason = [data[@"reason"] isKindOfClass:[NSString class]] ? data[@"reason"] : @"";
        if ([reason isEqualToString:@"superseded"]) {
            // A steered prompt replaced the running step; the
            // turn continues, so Working stays up.
            [self logChat:@"execution superseded; turn continues"];
            [self scheduleEventReload];
            return;
        }
        [self finishTurnWithReason:@"execution-interrupted"];
        return;
    }
    if ([type isEqualToString:@"session.compaction.failed"]) {
        [self logChat:[NSString stringWithFormat:@"compaction failed %@", [OCChatViewController errorSummaryFromErrorValue:data[@"error"]]]];
        NSString *text = [OCChatViewController errorTextFromErrorValue:data[@"error"] fallback:@"The chat could not be compacted."];
        [self bannerErrorText:text key:[OCChatViewController errorSummaryFromErrorValue:data[@"error"]]];
        [self scheduleEventReload];
        return;
    }
    if ([type isEqualToString:@"session.tool.failed"]) {
        [self logChat:[NSString stringWithFormat:@"tool failed %@", [OCChatViewController errorSummaryFromErrorValue:data[@"error"]]]];
        [self scheduleEventReload];
        return;
    }
    if ([type isEqualToString:@"session.error"]) {
        id errorValue = data[@"error"] ?: data;
        [self logChat:[NSString stringWithFormat:@"session error %@", [OCChatViewController errorSummaryFromErrorValue:errorValue]]];
        NSString *text = [OCChatViewController errorTextFromErrorValue:errorValue fallback:@"The model did not finish the reply."];
        [self bannerErrorText:text key:[OCChatViewController errorSummaryFromErrorValue:errorValue]];
        [self finishTurnWithReason:@"session-error"];
        return;
    }
    if ([type isEqualToString:@"session.status"]) {
        NSDictionary *status = [data[@"status"] isKindOfClass:[NSDictionary class]] ? data[@"status"] : nil;
        NSString *statusType = [status[@"type"] isKindOfClass:[NSString class]] ? status[@"type"] : @"";
        [self logChat:[NSString stringWithFormat:@"session status %@", statusType.length ? statusType : @"-"]];
        if ([statusType isEqualToString:@"busy"] || [statusType isEqualToString:@"retry"]) {
            self.sawBusyForTurn = YES;
            self.turnEndedIdle = NO;
            if (!self.waitingForReply) [self startPollingWithReason:@"status-busy"];
            [self scheduleEventReload];
        } else if ([statusType isEqualToString:@"idle"]) {
            [self finishTurnWithReason:@"status-idle"];
        }
        return;
    }
    if ([type isEqualToString:@"session.idle"]) {
        [self finishTurnWithReason:@"session-idle"];
        return;
    }
    // Any other session/message/permission/tool/form event refreshes this thread.
    if ([type containsString:@"message"] || [type containsString:@"session"] ||
        [type containsString:@"permission"] || [type containsString:@"tool"] ||
        [type containsString:@"form"] || [type containsString:@"question"]) {
        [self scheduleEventReload];
    }
}

// SSE can fire many events per second while text streams.
// Coalesce them into at most one reload per 0.5 s; the poll
// and the final fetch still guarantee the settled state.
- (void)scheduleEventReload {
    if (self.eventReloadScheduled) return;
    NSTimeInterval since = self.lastEventReloadAt ? -[self.lastEventReloadAt timeIntervalSinceNow] : 1e9;
    if (since >= 0.5) {
        self.lastEventReloadAt = [NSDate date];
        [self reloadMessages];
        return;
    }
    self.eventReloadScheduled = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((0.5 - since) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf.eventReloadScheduled = NO;
        strongSelf.lastEventReloadAt = [NSDate date];
        [strongSelf reloadMessages];
    });
}

- (void)serverClientEventStreamDidFail:(NSError *)error {
    // The client auto-reconnects. Polling keeps the thread live meanwhile.
    [self logChat:[NSString stringWithFormat:@"event stream failed: %@; polling continues", error.localizedDescription ?: @"unknown"]];
    if (self.waitingForReply && !self.pollTimer) [self startPollingWithReason:@"stream-failed"];
    else if (!self.waitingForReply) [self pollSessionStatus];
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

    if ([kind isEqualToString:@"error"]) {
        [self configureErrorCell:cell item:item row:indexPath.row];
    } else if ([kind isEqualToString:@"noreply"]) {
        [self configureNoReplyCell:cell item:item row:indexPath.row];
    } else if ([kind isEqualToString:@"permission"]) {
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

// A failed turn: the server's own message in plain words,
// styled as an error, with a Retry that resends the prompt.
- (void)configureErrorCell:(UITableViewCell *)cell item:(NSDictionary *)item row:(NSInteger)row {
    [self configureTurnOutcomeCell:cell item:item row:row isError:YES];
}

// A turn that ended with no reply at all: say so, and offer
// the same Retry instead of blank space.
- (void)configureNoReplyCell:(UITableViewCell *)cell item:(NSDictionary *)item row:(NSInteger)row {
    [self configureTurnOutcomeCell:cell item:item row:row isError:NO];
}

- (void)configureTurnOutcomeCell:(UITableViewCell *)cell item:(NSDictionary *)item row:(NSInteger)row isError:(BOOL)isError {
    UIView *markSlot = [[UIView alloc] init];
    markSlot.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:markSlot];
    UIImageView *mark = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:isError ? @"xmark.circle.fill" : @"exclamationmark.circle.fill"]];
    mark.tintColor = isError ? [OCTheme error] : [OCTheme warning];
    mark.translatesAutoresizingMaskIntoConstraints = NO;
    [markSlot addSubview:mark];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = item[@"text"];
    titleLabel.font = [OCTheme scaledFontOfSize:15 weight:UIFontWeightSemibold];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.textColor = [OCTheme textStrong];
    titleLabel.numberOfLines = 0;
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:titleLabel];

    NSString *detail = [item[@"detail"] isKindOfClass:[NSString class]] ? item[@"detail"] : @"";
    UILabel *detailLabel = [[UILabel alloc] init];
    detailLabel.text = detail;
    detailLabel.font = [OCTheme scaledFontOfSize:12 weight:UIFontWeightRegular];
    detailLabel.adjustsFontForContentSizeCategory = YES;
    detailLabel.textColor = [OCTheme textWeak];
    detailLabel.numberOfLines = 0;
    detailLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:detailLabel];

    UIButton *retryButton = [OCHitButton buttonWithType:UIButtonTypeSystem];
    [retryButton setTitle:@"Retry" forState:UIControlStateNormal];
    retryButton.titleLabel.font = [OCTheme scaledFontOfSize:13 weight:UIFontWeightMedium];
    retryButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    [retryButton setTitleColor:[OCTheme interactive] forState:UIControlStateNormal];
    retryButton.translatesAutoresizingMaskIntoConstraints = NO;
    [retryButton addTarget:self action:@selector(retryLastPrompt:) forControlEvents:UIControlEventTouchUpInside];
    [self addPressFeedbackToButton:retryButton scale:0.94];
    retryButton.tag = row;
    [cell.contentView addSubview:retryButton];

    NSMutableArray *constraints = [NSMutableArray arrayWithArray:@[
        [markSlot.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
        [markSlot.topAnchor constraintEqualToAnchor:titleLabel.topAnchor],
        [markSlot.widthAnchor constraintEqualToConstant:20],
        [markSlot.heightAnchor constraintEqualToConstant:20],
        [mark.centerXAnchor constraintEqualToAnchor:markSlot.centerXAnchor],
        [mark.centerYAnchor constraintEqualToAnchor:markSlot.centerYAnchor],
        [mark.widthAnchor constraintEqualToConstant:18],
        [mark.heightAnchor constraintEqualToConstant:18],
        [titleLabel.leadingAnchor constraintEqualToAnchor:markSlot.trailingAnchor constant:8],
        [titleLabel.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
        [titleLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [detailLabel.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [detailLabel.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
        [retryButton.leadingAnchor constraintEqualToAnchor:titleLabel.leadingAnchor],
        [retryButton.heightAnchor constraintEqualToConstant:32],
        [retryButton.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
    ]];
    if (detail.length) {
        [constraints addObjectsFromArray:@[
            [detailLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:2],
            [retryButton.topAnchor constraintEqualToAnchor:detailLabel.bottomAnchor constant:4],
        ]];
    } else {
        [constraints addObjectsFromArray:@[
            [detailLabel.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor],
            [detailLabel.heightAnchor constraintEqualToConstant:0],
            [retryButton.topAnchor constraintEqualToAnchor:titleLabel.bottomAnchor constant:4],
        ]];
    }
    [NSLayoutConstraint activateConstraints:constraints];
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
