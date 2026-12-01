// OCTerminalViewController - run shell commands in the project.
//
// OpenCode Mobile's Terminal is a live PTY over a websocket; this
// build has no terminal emulator, so the Terminal here is the
// server's shell API instead: type a command, run it, watch the
// output stream in. POST /api/session/:id/shell starts it, and
// GET /api/shell/:id/output is polled once a second until the
// output stops growing. Same commands the agent runs, same
// working directory as the session.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCTerminalViewController : UIViewController

- (instancetype)initWithSessionID:(NSString *)sessionID;

@end

NS_ASSUME_NONNULL_END
