// OCModelPickerViewController - pick the model, models only.
//
// The real OpenCode app's Model picker has no Agent section: one
// section per provider with its models, a checkmark on the current
// pick. Tapping a row switches it on the server at once and reports
// back through selectionChanged, so the chat's model chip updates.
// Models come from GET /api/model [{id, providerID, name}]. The
// agent stays the server default; it is not picked here.
//
// The picker is hosted in a compact Liquid Glass card above
// the composer (OCGlassCardViewController, like the + attach
// card), never a full-screen sheet: provider headers as small
// gray caps labels, rows are the model name only (no avatar)
// with a blue checkmark on the selected model, the list
// scrolling inside the card. Before the models arrive it shows
// a "Loading models…" row, and a failed or empty answer shows
// its own row, so the card body is never blank. Tapping a row
// dismisses the card (dismissHandler); tapping outside does
// too.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCModelPickerViewController : UIViewController

- (instancetype)initWithSessionID:(NSString *)sessionID
                  currentModelID:(nullable NSString *)modelID
                currentProviderID:(nullable NSString *)providerID;

/// Called on the main thread after a model switch lands, with
/// the model's display name so the chat chip can show it short.
@property (nonatomic, copy, nullable) void (^selectionChanged)(NSString * _Nullable modelID, NSString * _Nullable providerID, NSString * _Nullable modelName);

/// Called when a row is tapped so the host can dismiss the card.
@property (nonatomic, copy, nullable) void (^dismissHandler)(void);

@end

NS_ASSUME_NONNULL_END
