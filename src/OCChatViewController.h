// OCChatViewController - the chat UI: OpenCode Mobile's session
// chat, rebuilt natively.
//
// OpenCode Mobile (opencode-mobile/opencode-mobile, GPL-3.0) is
// the design reference — its session chat, todos sheet, changes
// review, model/agent picker, terminal and files screens were
// read for screens, layout and tokens; no OpenCode Mobile code
// runs here, there is no WebView, no React Native, and no pairing
// flow anywhere in this app.
//
// What it takes from OpenCode Mobile's design:
// - Theme: the default Porcelain preset (OCTheme): screen
//   #F8F8F8 / #121212, raised surfaces #FFFFFF / #1C1C1C, strong
//   text #171717 / #EDEDED, interactive #1456F7 / #8BA8FF,
//   success green, warning amber, error red, radii 8 / 12 / 18.
// - Thread: plain assistant text (no bubble), user messages as
//   right-aligned rounded bubbles (radius 8, raised surface with
//   a border) that fold past 12 lines, compact tool rows with a
//   status mark (spinner while running, check when done),
//   collapsible Thinking rows, shell command + output cards, and
//   an inline Approval card instead of a modal alert.
// - Composer: a floating glass pill (radius 28, blurred) with
//   the editor on top and a toolbar row under it: a circular +
//   button, the model chip with a bolt icon, a mic button, and a
//   circular voice/send button on the right. Chat content scrolls
//   behind the glass and shows through it blurred. The + button
//   opens a glass attach card (Camera, Photo or Video, Files,
//   Project file, Paste); attached files ride in a chip strip
//   above the pill.
// - Pills above the composer: "Needs you" (amber) while a
//   permission waits, "Todos" with the done count, "Review
//   changes" with the changed-file count — the reference's pill
//   slots, opening the matching screen.
// - Menu: Review changes, Todos, Files, Terminal, Fork session,
//   Revert — the reference's session actions, in the top bar.
// - Model picker: a glass card with one section per provider with
//   its models, like the real OpenCode app — no Agent section here.
//
// What it talks to: our OpenCode CLI server (opencode serve on
// 127.0.0.1:4096) directly, through OCServerClient — HTTP Basic
// auth (user opencode, password from the Keychain) on every call,
// the same 2.3.0 API the old native chat used (GET/POST
// /api/session, GET /api/session/:id/message, POST
// /api/session/:id/prompt, GET /api/model, POST
// /api/session/:id/model, GET /api/session/:id/todo, GET /api/session/:id/diff, POST
// /api/session/:id/fork, POST /api/session/:id/revert,
// GET /api/session/:id/permission, GET /api/event SSE).
// No pairing, no connect screen, no QR, no sign-in.
// Streaming is the SSE event stream plus a 2 s poll while the
// agent is busy, stopping when the session goes idle.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCChatViewController : UIViewController

- (instancetype)initWithSession:(NSDictionary *)session;

@end

NS_ASSUME_NONNULL_END
