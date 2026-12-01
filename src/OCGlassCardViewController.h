// OCGlassCardViewController - a reusable dark glass popup card.
//
// The Grok app's popup card: a rounded dark glass card (radius ~30)
// with a gray circular icon + bold white label per row, floating
// above the composer, anchored bottom-left, ~70% wide for menus.
// The card hosts any content view controller and sizes from its
// preferredContentSize, capped at ~60% of the screen, scrolling
// inside when taller. A dimming view covers the rest of the screen;
// tapping outside dismisses. Dark glass (UIBlurEffectStyleDark) in
// both light and dark mode, like the reference.
//
// The presenter passes the bottom offset: the distance from the
// composer's top edge to the bottom of the screen, plus 8, so the
// card's bottom sits 8 pt above the composer pill (the composer
// may be above the keyboard when the card opens).
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCGlassCardViewController : UIViewController

- (instancetype)initWithContentViewController:(UIViewController *)content
                              widthFraction:(CGFloat)widthFraction
                               bottomOffset:(CGFloat)bottomOffset;

/// The hosted content view controller.
@property (nonatomic, strong, readonly) UIViewController *contentViewController;

@end

NS_ASSUME_NONNULL_END
