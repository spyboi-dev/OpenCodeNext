// OCAttachCardViewController - the + button's attach menu.
//
// A plain menu hosted in the glass card: Camera, Photo or Video,
// Files, then a divider, then Project file and Paste. Rows are the
// reference's gray circular icon + bold white label. The card picks
// nothing itself: tapping a row reports the action through
// selectionHandler and the chat owns the camera/photo/files pickers,
// the project-file pick and the paste.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCAttachCardViewController : UIViewController

/// Called on the main thread with the tapped row's action:
// "Camera", "Photo or Video", "Files", "Project file" or "Paste".
@property (nonatomic, copy, nullable) void (^selectionHandler)(NSString *action);

@end

NS_ASSUME_NONNULL_END
