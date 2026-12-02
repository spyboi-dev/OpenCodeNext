// OCGlassCardViewController - a reusable Liquid Glass popup card (see the header).
#import "OCGlassCardViewController.h"
#import "OCTheme.h"

static const CGFloat OCGlassCardCornerRadius = 30;
static const CGFloat OCGlassCardMaxHeightFraction = 0.60;
// The card hugs its content's preferred width; this margin is
// only the cap that keeps it off the screen edges.
static const CGFloat OCGlassCardSideMargin = 12;

@interface OCGlassCardPresentationController : UIPresentationController
@property (nonatomic, strong) UIView *dimmingView;
@property (nonatomic, weak) UIView *anchorView;
@property (nonatomic, assign) CGFloat anchorSpacing;
@property (nonatomic, assign) CGFloat anchorTopInWindow;
// YES from the start of a presentation or dismissal until it
// ends. While set, layout passes never move the card: the
// frame is settled up front and held through the transition,
// so the card cannot jump, flicker, or flash a remnant at a
// stale frame while its transform is applied.
@property (nonatomic, assign) BOOL transitionInFlight;
- (void)relayoutCardAnimated:(BOOL)animated;
@end

@interface OCGlassCardViewController () <UIViewControllerTransitioningDelegate, UIViewControllerAnimatedTransitioning>
@property (nonatomic, strong) UIViewController *contentViewController;
@property (nonatomic, weak) UIView *anchorView;
@property (nonatomic, assign) CGFloat anchorSpacing;
@property (nonatomic, strong) UIVisualEffectView *effectView;
@property (nonatomic, assign) BOOL presentingCard;
@end

@implementation OCGlassCardViewController

- (instancetype)initWithContentViewController:(UIViewController *)content
                                 anchorView:(UIView *)anchorView
                              anchorSpacing:(CGFloat)anchorSpacing {
    if ((self = [super init])) {
        _contentViewController = content;
        _anchorView = anchorView;
        _anchorSpacing = anchorSpacing;
        self.modalPresentationStyle = UIModalPresentationCustom;
        self.transitioningDelegate = self;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    // Liquid Glass (iOS 26+): real system glass, not a blur.
    // On older iOS there is no glass; the card falls back to an
    // opaque raised surface so the rows stay readable.
    self.effectView = [OCTheme liquidGlassEffectView];
    if (!self.effectView.effect) self.effectView.backgroundColor = [OCTheme surfaceRaised];
    self.effectView.layer.cornerRadius = OCGlassCardCornerRadius;
    self.effectView.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.12].CGColor;
    self.effectView.layer.borderWidth = 1;
    self.effectView.clipsToBounds = YES;
    self.effectView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.effectView];
    [NSLayoutConstraint activateConstraints:@[
        [self.effectView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.effectView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.effectView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.effectView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
    ]];

    [self addChildViewController:self.contentViewController];
    self.contentViewController.view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.effectView.contentView addSubview:self.contentViewController.view];
    [NSLayoutConstraint activateConstraints:@[
        [self.contentViewController.view.topAnchor constraintEqualToAnchor:self.effectView.contentView.topAnchor],
        [self.contentViewController.view.leadingAnchor constraintEqualToAnchor:self.effectView.contentView.leadingAnchor],
        [self.contentViewController.view.trailingAnchor constraintEqualToAnchor:self.effectView.contentView.trailingAnchor],
        [self.contentViewController.view.bottomAnchor constraintEqualToAnchor:self.effectView.contentView.bottomAnchor],
    ]];
    [self.contentViewController didMoveToParentViewController:self];
}

// A child content controller that grows (the model picker after its
// models load) reports a new preferredContentSize; relay it so the
// presentation controller animates the card to the new height
// instead of snapping. During a transition the presentation
// controller holds the frame steady and applies the new size
// once the card has settled.
- (void)preferredContentSizeDidChangeForChildContentContainer:(id<UIContentContainer>)container {
    [super preferredContentSizeDidChangeForChildContentContainer:container];
    OCGlassCardPresentationController *pc = (OCGlassCardPresentationController *)self.presentationController;
    [pc relayoutCardAnimated:YES];
}

#pragma mark - Transitioning delegate

- (UIPresentationController *)presentationControllerForPresentedViewController:(UIViewController *)presented
                                                      presentingViewController:(UIViewController *)presenting
                                                          sourceViewController:(UIViewController *)source {
    OCGlassCardPresentationController *pc = [[OCGlassCardPresentationController alloc] initWithPresentedViewController:presented presentingViewController:presenting];
    pc.anchorView = self.anchorView;
    pc.anchorSpacing = self.anchorSpacing;
    // Seed the window-space fallback from the anchor's current
    // position; the live conversion below takes over as soon as
    // both views are in a window.
    pc.anchorTopInWindow = self.anchorView.window
        ? CGRectGetMinY([self.anchorView convertRect:self.anchorView.bounds toView:nil])
        : NAN;
    return pc;
}

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForPresentedController:(UIViewController *)presented
                                                                 presentingController:(UIViewController *)presenting
                                                                     sourceController:(UIViewController *)source {
    self.presentingCard = YES;
    return self;
}

- (id<UIViewControllerAnimatedTransitioning>)animationControllerForDismissedController:(UIViewController *)dismissed {
    self.presentingCard = NO;
    return self;
}

#pragma mark - Animated transitioning (small spring pop)

- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)transitionContext {
    return self.presentingCard ? 0.35 : 0.25;
}

- (void)animateTransition:(id<UIViewControllerContextTransitioning>)transitionContext {
    UIView *container = transitionContext.containerView;
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    if (self.presentingCard) {
        UIViewController *toVC = [transitionContext viewControllerForKey:UITransitionContextToViewControllerKey];
        UIView *card = [transitionContext viewForKey:UITransitionContextToViewKey];
        [container addSubview:card];
        // Settle the final anchored frame before anything
        // renders, so the first frame on screen is already the
        // right one. The presentation controller holds this
        // frame through the whole transition.
        CGRect frame = [transitionContext finalFrameForViewController:toVC];
        card.frame = frame;
        [card layoutIfNeeded];
        // Origin-aware: the card grows out of its bottom edge,
        // the side facing the composer it belongs to. Both
        // cards sit at the left margin, so they grow from
        // their bottom-left. Transform and opacity only,
        // spring-settled; Reduce Motion fades.
        CGFloat anchorX = frame.origin.x <= OCGlassCardSideMargin + 1 ? 0.18 : 0.5;
        if (!reduceMotion) {
            card.layer.anchorPoint = CGPointMake(anchorX, 1.0);
            card.layer.position = CGPointMake(frame.origin.x + frame.size.width * anchorX, frame.origin.y + frame.size.height);
            card.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(0.96, 0.96),
                                                     CGAffineTransformMakeTranslation(0, 10));
        }
        card.alpha = 0;
        [UIView animateWithDuration:reduceMotion ? 0.2 : 0.35 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0.6 options:0 animations:^{
            card.transform = CGAffineTransformIdentity;
            card.alpha = 1;
        } completion:^(BOOL finished) {
            (void)finished;
            // Land exactly on the presentation controller's
            // frame: restore the anchor point, then re-apply
            // the final frame rather than a centre captured
            // before the animation.
            card.transform = CGAffineTransformIdentity;
            card.layer.anchorPoint = CGPointMake(0.5, 0.5);
            card.frame = [transitionContext finalFrameForViewController:toVC];
            [transitionContext completeTransition:YES];
        }];
    } else {
        UIView *card = [transitionContext viewForKey:UITransitionContextFromViewKey];
        // The frame stays exactly where presentation left it;
        // only the transform and opacity move, so nothing can
        // flash at a recomputed position on the way out.
        [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
            if (!reduceMotion) card.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(0.97, 0.97),
                                                                         CGAffineTransformMakeTranslation(0, 6));
            card.alpha = 0;
        } completion:^(BOOL finished) {
            (void)finished;
            if (transitionContext.transitionWasCancelled) {
                card.transform = CGAffineTransformIdentity;
                card.alpha = 1;
            }
            [transitionContext completeTransition:!transitionContext.transitionWasCancelled];
        }];
    }
}

@end

#pragma mark - Presentation controller

@implementation OCGlassCardPresentationController

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// The composer rides the keyboard, so the card must re-anchor
// when the keyboard moves. The presenting view moves the
// composer in its own keyboard handler; relayout is deferred a
// runloop pass so the anchor has its new frame first, and the
// card glides to the new anchor instead of snapping.
- (void)keyboardFrameChanged:(NSNotification *)note {
    (void)note;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf relayoutCardAnimated:YES];
    });
}

// Move the card to its current anchored frame. While a
// transition is in flight the frame is held steady and this
// does nothing; the settle at the end of the transition
// applies whatever changed meanwhile.
- (void)relayoutCardAnimated:(BOOL)animated {
    if (self.transitionInFlight || !self.presentedView) return;
    CGRect frame = [self frameOfPresentedViewInContainerView];
    if (CGRectEqualToRect(frame, self.presentedView.frame)) return;
    if (!animated || UIAccessibilityIsReduceMotionEnabled()) {
        self.presentedView.frame = frame;
        return;
    }
    [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.9 initialSpringVelocity:0.4 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
        self.presentedView.frame = frame;
    } completion:nil];
}

- (void)presentationTransitionWillBegin {
    // Settle the anchored frame up front, then hold it through
    // the whole transition.
    self.presentedView.frame = [self frameOfPresentedViewInContainerView];
    self.transitionInFlight = YES;
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center addObserver:self selector:@selector(keyboardFrameChanged:) name:UIKeyboardWillChangeFrameNotification object:nil];
    [center addObserver:self selector:@selector(keyboardFrameChanged:) name:UIKeyboardDidChangeFrameNotification object:nil];
    self.dimmingView = [[UIView alloc] initWithFrame:self.containerView.bounds];
    self.dimmingView.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.35];
    self.dimmingView.alpha = 0;
    self.dimmingView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dimmingTapped)];
    [self.dimmingView addGestureRecognizer:tap];
    [self.containerView insertSubview:self.dimmingView atIndex:0];
    id<UIViewControllerTransitionCoordinator> coordinator = self.presentedViewController.transitionCoordinator;
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        (void)context;
        self.dimmingView.alpha = 1;
    } completion:nil];
}

- (void)presentationTransitionDidEnd:(BOOL)completed {
    self.transitionInFlight = NO;
    if (!completed) return;
    // Apply anything that changed while the frame was held
    // (models arriving, the keyboard settling) as one smooth
    // move now that the card has landed.
    [self relayoutCardAnimated:YES];
}

- (void)dismissalTransitionWillBegin {
    // Hold the frame for the whole dismissal: recomputing it
    // while hierarchies are in flux is what flashed the card
    // at a stale position on the way out.
    self.transitionInFlight = YES;
    id<UIViewControllerTransitionCoordinator> coordinator = self.presentedViewController.transitionCoordinator;
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> context) {
        (void)context;
        self.dimmingView.alpha = 0;
    } completion:nil];
}

- (void)dismissalTransitionDidEnd:(BOOL)completed {
    self.transitionInFlight = NO;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if (completed) {
        [self.dimmingView removeFromSuperview];
    } else {
        [self relayoutCardAnimated:NO];
    }
}

- (void)dimmingTapped {
    [self.presentedViewController dismissViewControllerAnimated:YES completion:nil];
}

- (CGRect)frameOfPresentedViewInContainerView {
    CGRect bounds = self.containerView.bounds;
    // The card sizes flexibly from the hosted content's
    // preferredContentSize: the width the content measured
    // from its longest row, capped so the card keeps a side
    // margin from both screen edges, and the height its rows
    // need, capped at 60% of the screen (the content scrolls
    // past the cap). No fixed width or height.
    CGSize contentSize = CGSizeZero;
    if ([self.presentedViewController isKindOfClass:[OCGlassCardViewController class]]) {
        contentSize = ((OCGlassCardViewController *)self.presentedViewController).contentViewController.preferredContentSize;
    }
    CGFloat maxWidth = MAX(0, bounds.size.width - 2 * OCGlassCardSideMargin);
    CGFloat width = contentSize.width > 0 ? MIN(contentSize.width, maxWidth) : MIN(280, maxWidth);
    CGFloat contentHeight = contentSize.height > 0 ? contentSize.height : 320;
    CGFloat height = MIN(contentHeight, bounds.size.height * OCGlassCardMaxHeightFraction);
    CGFloat x = bounds.origin.x + OCGlassCardSideMargin;
    // Bottom-anchor to the composer: convert the anchor's top
    // edge into container coordinates fresh on every layout, so
    // the card sits anchorSpacing above the composer whether the
    // keyboard is up or down. A precomputed offset from the
    // presenting view's height put the cards far too high when
    // the container's bounds differed from that view's. The
    // live conversion only runs while the anchor and the
    // container share a window; converting across hierarchies
    // returns garbage and parks the card at a stale frame. If
    // the anchor is not in the container's window yet, fall
    // back to its last window-space top edge, then to the
    // container's bottom.
    CGFloat anchorTop;
    if (self.anchorView.window && self.anchorView.window == self.containerView.window) {
        CGRect anchorFrame = [self.containerView convertRect:self.anchorView.bounds fromView:self.anchorView];
        anchorTop = CGRectGetMinY(anchorFrame);
        self.anchorTopInWindow = CGRectGetMinY([self.anchorView convertRect:self.anchorView.bounds toView:nil]);
    } else if (!isnan(self.anchorTopInWindow) && self.containerView.window) {
        anchorTop = [self.containerView convertPoint:CGPointMake(0, self.anchorTopInWindow) fromView:nil].y;
    } else {
        anchorTop = bounds.origin.y + bounds.size.height;
    }
    CGFloat bottom = anchorTop - self.anchorSpacing;
    CGFloat y = bottom - height;
    CGFloat topLimit = bounds.origin.y + self.containerView.safeAreaInsets.top + 8;
    if (y < topLimit) {
        height = MAX(0, bottom - topLimit);
        y = topLimit;
    }
    return CGRectMake(x, y, width, height);
}

- (void)containerViewWillLayoutSubviews {
    [super containerViewWillLayoutSubviews];
    // While a transition runs, the frame settled at its start
    // is final: a layout pass must not recompute it under the
    // animator's transform.
    if (self.transitionInFlight) return;
    self.presentedView.frame = [self frameOfPresentedViewInContainerView];
}

@end
