// OCFilesViewController - browse the workspace through /api/fs.
//
// In pick mode (pickMode) a file tap reports its guest path through
// selectionHandler instead of opening it, so the chat's attach card
// can attach a project file without uploading it.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCFilesViewController : UIViewController
- (void)reload;

/// Pick mode: tapping a file reports its guest path and does not
/// open it. Directories still navigate, carrying the pick along.
@property (nonatomic, assign) BOOL pickMode;
@property (nonatomic, copy, nullable) void (^selectionHandler)(NSString *guestPath);
@end

NS_ASSUME_NONNULL_END
