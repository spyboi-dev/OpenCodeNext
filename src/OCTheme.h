// OCTheme - the app's design tokens.
//
// OpenCode Mobile's default Porcelain theme (opencode-mobile/
// opencode-mobile, GPL-3.0, ThemePresets/porcelain.json), rebuilt
// here as native dynamic UIColors: the hex values and the token
// names are the design reference; no OpenCode Mobile code is in
// this file. Light first, dark second, resolved by the system
// trait, so the app follows Light/Dark like the reference does.
//
// Tokens:
//   backgroundBase  screen background
//   surfaceBase     grouped rows, the session list
//   surfaceRaised   cards, user bubbles, the composer pill
//   surfaceSuccess  / surfaceCritical: tinted fills for ok / error
//   textStrong / textBase / textWeak / textWeaker
//   textInteractive links and the model chip
//   borderWeak / borderWeaker
//   buttonPrimary   the filled action button (near-black light,
//                   near-white dark); onButtonPrimary is its text
//   interactive / success / warning / error: status colours
//   diffAdd / diffDelete: unified-diff line colours
// Radii: 8 / 12 / 18, the reference's small / medium / large.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCTheme : NSObject
+ (UIColor *)backgroundBase;
+ (UIColor *)surfaceBase;
+ (UIColor *)surfaceRaised;
+ (UIColor *)surfaceSuccess;
+ (UIColor *)surfaceCritical;
+ (UIColor *)textStrong;
+ (UIColor *)textBase;
+ (UIColor *)textWeak;
+ (UIColor *)textWeaker;
+ (UIColor *)textInteractive;
+ (UIColor *)borderWeak;
+ (UIColor *)borderWeaker;
+ (UIColor *)buttonPrimary;
+ (UIColor *)onButtonPrimary;
+ (UIColor *)composerControlBackground;
+ (UIColor *)interactive;
+ (UIColor *)success;
+ (UIColor *)warning;
+ (UIColor *)error;
+ (UIColor *)diffAdd;
+ (UIColor *)diffDelete;

/// Liquid Glass (iOS 26+): the system glass surface for custom
/// elements — the composer pill, the attach card, the Model picker
/// sheet background. The established pattern (TermX's
/// TXLiquidGlassEffectView): a UIVisualEffectView hosting
/// UIGlassEffectStyleRegular, one glass surface per control with
/// the content plain on top. On older iOS the class is missing and
/// the view comes back with no effect; callers check .effect and
/// fall back to an opaque theme surface there. Real glass, not a
/// blur.
+ (UIVisualEffectView *)liquidGlassEffectView;

/// Dynamic Type fonts: the chat hierarchy is fixed point sizes
/// at the default text size (body 17, meta 12, mono 13), scaled
/// by UIFontMetrics so Larger Text grows the thread instead of
/// being ignored. Labels using these also set
/// adjustsFontForContentSizeCategory.
+ (UIFont *)scaledFontOfSize:(CGFloat)size weight:(UIFontWeight)weight;
+ (UIFont *)scaledMonospacedFontOfSize:(CGFloat)size weight:(UIFontWeight)weight;
@end

static const CGFloat OCThemeRadiusSmall = 8;
static const CGFloat OCThemeRadiusMedium = 12;
static const CGFloat OCThemeRadiusLarge = 18;

NS_ASSUME_NONNULL_END
