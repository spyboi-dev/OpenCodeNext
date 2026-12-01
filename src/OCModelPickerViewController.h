// OCModelPickerViewController - pick the model and the agent.
//
// OpenCode Mobile's model picker, rebuilt natively: a sheet with
// an Agent section first, then one section per provider with its
// models, a checkmark on the current pick. Tapping a row switches
// it on the server at once and reports back through
// selectionChanged, so the chat's model chip updates. Agents come
// from GET /api/agent [{name, description, mode}], models from
// GET /api/model [{id, providerID, name}].
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCModelPickerViewController : UIViewController

- (instancetype)initWithSessionID:(NSString *)sessionID
                  currentModelID:(nullable NSString *)modelID
                currentProviderID:(nullable NSString *)providerID
                    currentAgent:(nullable NSString *)agent;

/// Called on the main thread after a model or agent switch lands.
@property (nonatomic, copy, nullable) void (^selectionChanged)(NSString * _Nullable modelID, NSString * _Nullable providerID, NSString * _Nullable agent);

@end

NS_ASSUME_NONNULL_END
