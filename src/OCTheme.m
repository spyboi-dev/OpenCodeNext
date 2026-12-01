// OCTheme - Porcelain tokens (see the header).
#import "OCTheme.h"

static UIColor *OCThemeColor(uint32_t light, uint32_t dark) {
    return [UIColor colorWithDynamicProvider:^UIColor * _Nonnull(UITraitCollection * _Nonnull traits) {
        uint32_t v = traits.userInterfaceStyle == UIUserInterfaceStyleDark ? dark : light;
        return [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0
                               green:((v >> 8) & 0xFF) / 255.0
                                blue:(v & 0xFF) / 255.0
                               alpha:1.0];
    }];
}

static UIColor *OCThemeColorAlpha(uint32_t light, uint32_t dark, CGFloat lightAlpha, CGFloat darkAlpha) {
    return [UIColor colorWithDynamicProvider:^UIColor * _Nonnull(UITraitCollection * _Nonnull traits) {
        BOOL darkMode = traits.userInterfaceStyle == UIUserInterfaceStyleDark;
        uint32_t v = darkMode ? dark : light;
        return [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0
                               green:((v >> 8) & 0xFF) / 255.0
                                blue:(v & 0xFF) / 255.0
                               alpha:darkMode ? darkAlpha : lightAlpha];
    }];
}

@implementation OCTheme
+ (UIColor *)backgroundBase { return OCThemeColor(0xF8F8F8, 0x121212); }
+ (UIColor *)surfaceBase { return OCThemeColor(0xF8F8F8, 0x121212); }
+ (UIColor *)surfaceRaised { return OCThemeColor(0xFFFFFF, 0x1C1C1C); }
+ (UIColor *)surfaceSuccess { return OCThemeColor(0xE3F5EA, 0x12261A); }
+ (UIColor *)surfaceCritical { return OCThemeColor(0xFCECEC, 0x2A1414); }
+ (UIColor *)textStrong { return OCThemeColor(0x171717, 0xEDEDED); }
+ (UIColor *)textBase { return OCThemeColor(0x6F6F6F, 0xA0A0A0); }
+ (UIColor *)textWeak { return OCThemeColor(0x8F8F8F, 0x707070); }
+ (UIColor *)textWeaker { return OCThemeColor(0xC7C7C7, 0x505050); }
+ (UIColor *)textInteractive { return OCThemeColor(0x1456F7, 0xC0D4FB); }
+ (UIColor *)borderWeak { return OCThemeColor(0xE5E5E5, 0x282828); }
+ (UIColor *)borderWeaker { return OCThemeColor(0xF0F0F0, 0x232323); }
+ (UIColor *)buttonPrimary { return OCThemeColor(0x171717, 0xEDEDED); }
+ (UIColor *)onButtonPrimary { return OCThemeColor(0xFFFFFF, 0x121212); }
+ (UIColor *)composerControlBackground { return OCThemeColorAlpha(0x000000, 0xFFFFFF, 0.06, 0.12); }
+ (UIColor *)interactive { return OCThemeColor(0x1456F7, 0x8BA8FF); }
+ (UIColor *)success { return OCThemeColor(0x089B00, 0x4EC97A); }
+ (UIColor *)warning { return OCThemeColor(0xC78B05, 0xE0B04A); }
+ (UIColor *)error { return OCThemeColor(0xCB321C, 0xE85A5A); }
+ (UIColor *)diffAdd { return OCThemeColor(0x089B00, 0x7AE0A0); }
+ (UIColor *)diffDelete { return OCThemeColor(0xCB321C, 0xE85A5A); }
+ (UIVisualEffectView *)liquidGlassEffectView {
    // Runtime class check, not @available: @available needs the
    // availability runtime symbol, which this link does not provide.
    // On older iOS the class is missing and the effect stays nil.
    UIVisualEffect *effect = nil;
    if (NSClassFromString(@"UIGlassEffect")) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
        effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
#pragma clang diagnostic pop
    }
    UIVisualEffectView *effectView = [[UIVisualEffectView alloc] initWithEffect:effect];
    effectView.translatesAutoresizingMaskIntoConstraints = NO;
    return effectView;
}

+ (UIFont *)scaledFontOfSize:(CGFloat)size weight:(UIFontWeight)weight {
    UIFont *base = [UIFont systemFontOfSize:size weight:weight];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:base];
}

+ (UIFont *)scaledMonospacedFontOfSize:(CGFloat)size weight:(UIFontWeight)weight {
    UIFont *base = [UIFont monospacedSystemFontOfSize:size weight:weight];
    return [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:base];
}
@end
