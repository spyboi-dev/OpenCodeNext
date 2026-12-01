// OCModelPickerViewController - pick the model, models only.
//
// The real OpenCode app's Model picker has no Agent section: one
// section per provider with its models, a checkmark on the current
// pick. Tapping a row switches it on the server at once and reports
// back through selectionChanged, so the chat's model chip updates.
// Models come from GET /api/model [{id, providerID, name}]. The
// agent stays the server default; it is not picked here.
//
// The picker is a proper navigation sheet, not a popup card: a
// "Model" title with a Done checkmark, provider headers as small
// gray caps labels, rows are the model name only (no avatar) with
// a blue checkmark on the selected model. The sheet's background
// is Liquid Glass (UIGlassEffect, iOS 26+); the list scrolls
// cleanly with the header fully visible, nothing clipped at the
// top. Tapping a row or Done dismisses the sheet (dismissHandler).
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCModelPickerViewController : UIViewController

- (instancetype)initWithSessionID:(NSString *)sessionID
                  currentModelID:(nullable NSString *)modelID
                currentProviderID:(nullable NSString *)providerID;

/// Called on the main thread after a model switch lands.
@property (nonatomic, copy, nullable) void (^selectionChanged)(NSString * _Nullable modelID, NSString * _Nullable providerID);

/// Called when a row is tapped so the host can dismiss the card.
@property (nonatomic, copy, nullable) void (^dismissHandler)(void);

@end

NS_ASSUME_NONNULL_END
