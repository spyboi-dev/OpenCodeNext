// OCModelPickerViewController - pick the model, models only.
//
// The real OpenCode app's Model picker has no Agent section: one
// section per provider with its models, a checkmark on the current
// pick, and a Done button top right. Tapping a row switches it on
// the server at once and reports back through selectionChanged, so
// the chat's model chip updates. Models come from GET /api/model
// [{id, providerID, name}]. The agent stays the server default;
// it is not picked here.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCModelPickerViewController : UIViewController

- (instancetype)initWithSessionID:(NSString *)sessionID
                  currentModelID:(nullable NSString *)modelID
                currentProviderID:(nullable NSString *)providerID;

/// Called on the main thread after a model switch lands.
@property (nonatomic, copy, nullable) void (^selectionChanged)(NSString * _Nullable modelID, NSString * _Nullable providerID);

@end

NS_ASSUME_NONNULL_END
