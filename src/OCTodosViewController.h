// OCTodosViewController - the session's todo list.
//
// OpenCode Mobile's Todos sheet, rebuilt natively: a progress line
// ("3 of 5 completed", counts bold) over rows with a status mark
// and the todo text. Status: pending is an empty circle,
// in_progress a spinner, completed a green check, cancelled a
// grey cross. Priority, when the server sends one, is a small
// grey label on the right. The list is read-only: todos are the
// agent's plan, and the server has no endpoint to edit them.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCTodosViewController : UIViewController

- (instancetype)initWithSessionID:(NSString *)sessionID;

@end

NS_ASSUME_NONNULL_END
