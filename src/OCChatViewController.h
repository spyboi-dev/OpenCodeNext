// OCChatViewController - the chat UI: a NATIVE t3code-style chat
// for one OpenCode session. t3code (pingdotgg/t3code, MIT) is the
// design reference only — its mobile app (apps/mobile) and web UI
// (apps/web) were read for screens, layout and tokens; no t3code
// code runs here, there is no WebView, no React Native, and no t3
// server anywhere in this app (removed 2026-11-27: the user said
// "use our opencode cli server and native t3code ui").
//
// What it takes from t3code's mobile design:
// - Thread: plain assistant text (no bubble), user messages as
//   right-aligned rounded bubbles that fold past 12 lines,
//   compact tool rows with a status dot (spinner while running,
//   check when done), collapsible Thinking rows, shell command +
//   output cards, and an inline Approval card ("APPROVAL NEEDED",
//   Allow once / Always allow / Deny) instead of a modal alert.
// - Composer: a floating glass pill (radius 27, bordered) with
//   the editor on top and a toolbar row under it: model chip on
//   the left, a circular send/stop button on the right.
// - Colours are t3code's own tokens (apps/mobile generated theme):
//   screen #fcfcfc / #0a0a0a, card #ffffff / #111111, grouped
//   #f4f4f5 / #1a1b1b, composer surface, border #e4e4e7 /
//   #191919, foreground #27272a / #f5f5f5, secondary #6f6f79 /
//   #838383, primary #1b4ed8 / #346bf1, prominent action
//   #27272a / #f5f5f5.
// - Thread list (OCSessionsViewController): rows with title,
//   relative time and model, a Working mark on busy sessions,
//   grouped Today / Earlier, + starts a new thread.
//
// What it talks to: our OpenCode CLI server (opencode serve on
// 127.0.0.1:4096) directly, through OCServerClient — HTTP Basic
// auth (user opencode, password from the Keychain) on every call,
// the same 2.3.0 API the old native chat used (GET/POST
// /api/session, GET /api/session/:id/message, POST
// /api/session/:id/prompt, GET /api/model, POST
// /api/session/:id/model, GET /api/event SSE, permission fetch +
// reply). No pairing, no connect screen, no QR, no sign-in.
// Streaming is the SSE event stream plus a 2 s poll while the
// agent is busy, stopping when the session goes idle.
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface OCChatViewController : UIViewController

- (instancetype)initWithSession:(NSDictionary *)session;

@end

NS_ASSUME_NONNULL_END
