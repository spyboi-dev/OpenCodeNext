// OCChangesViewController - review what the session changed.
//
// OpenCode Mobile's Changes view, rebuilt natively: one section
// per changed file with a diff stat ("+12 −3"), tap a file to
// open its unified diff (added lines green, removed lines red,
// hunk headers grey), and a Revert button that undoes the
// session's changes — with Unrevert offered after a revert, the
// way the reference pairs them. The diff comes from
// GET /api/session/:id/diff: [{file, patch, additions, deletions,
// status}].
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCChangesViewController : UIViewController

- (instancetype)initWithSessionID:(NSString *)sessionID;

@end

NS_ASSUME_NONNULL_END
