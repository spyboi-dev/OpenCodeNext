// OCAttachCardViewController - the + button's attach menu.
//
// A plain menu hosted in the glass card: Camera, Photo or Video,
// Files, then a divider, then Project file. Rows are the
// reference's gray circular icon + bold white label. The card
// hugs its rows: its preferred size is measured from the
// longest label and the row count, so there is no blank space.
// The card picks nothing itself: tapping a row reports the
// action through selectionHandler and the chat owns the
// camera/photo/files pickers and the project-file pick.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCAttachCardViewController : UIViewController

/// Called on the main thread with the tapped row's action:
/// "Camera", "Photo or Video", "Files" or "Project file".
@property (nonatomic, copy, nullable) void (^selectionHandler)(NSString *action);

@end

NS_ASSUME_NONNULL_END
