// OCGlassCardViewController - a reusable Liquid Glass popup card.
//
// The Grok app's popup card: a rounded glass card (radius ~30)
// with a gray circular icon + bold white label per row, floating
// above the composer, anchored bottom-left, ~70% wide for menus.
// The card hosts any content view controller and sizes from its
// preferredContentSize, capped at ~60% of the screen, scrolling
// inside when taller. A dimming view covers the rest of the screen;
// tapping outside dismisses. The card is real Liquid Glass
// (UIGlassEffect, iOS 26+), not a blur — dark in dark mode, like
// the reference. On older iOS there is no glass; the card falls
// back to an opaque raised surface.
//
// The presenter passes the composer as the anchor view. The
// presentation controller converts the anchor's top edge into
// the presentation container's coordinates on every layout, so
// the card's bottom sits the requested spacing above the
// composer whether the keyboard is up or down and whatever the
// container's own bounds are. The anchored frame is settled
// before the presentation animation begins and held through
// both transitions, so the card never jumps or flashes at a
// stale frame; size and keyboard changes after it lands
// animate to the new frame.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCGlassCardViewController : UIViewController

- (instancetype)initWithContentViewController:(UIViewController *)content
                              widthFraction:(CGFloat)widthFraction
                                 anchorView:(UIView *)anchorView
                              anchorSpacing:(CGFloat)anchorSpacing;

/// The hosted content view controller.
@property (nonatomic, strong, readonly) UIViewController *contentViewController;

@end

NS_ASSUME_NONNULL_END
