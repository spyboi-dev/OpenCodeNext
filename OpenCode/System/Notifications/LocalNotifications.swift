import Dependencies
import Foundation
import UserNotifications

/// Local notifications for session events, posted by this iPhone while
/// OpenCode is running. There is no push service behind them: Home's live
/// session state decides when one posts, and tapping it opens the session.
nonisolated struct LocalNotificationsClient: Sendable {
  var post: @Sendable (_ event: InAppNotice.Event, _ key: String, _ serverKey: String) async -> Void
}

nonisolated extension LocalNotificationsClient: DependencyKey {
  static let liveValue = Self { event, key, serverKey in
    await LocalNotifications.post(event, key: key, serverKey: serverKey)
  }
  static let testValue = Self { _, _, _ in }
}

nonisolated extension DependencyValues {
  var localNotifications: LocalNotificationsClient {
    get { self[LocalNotificationsClient.self] }
    set { self[LocalNotificationsClient.self] = newValue }
  }
}

nonisolated enum LocalNotifications {
  static func content(for event: InAppNotice.Event, serverKey: String) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = event.title.isEmpty ? "Session" : event.title
    content.body = event.kind == .needsInput ? "Needs your input" : "Done"
    content.sound = .default
    content.threadIdentifier = event.sessionID
    // No "v" key: delivered-notification cleanup reads this shape as a
    // local notice, not an encrypted push preview.
    content.userInfo = [
      "opencode": [
        "sessionID": event.sessionID,
        "status": event.kind == .needsInput ? "needs-input" : "done",
        "serverKey": serverKey,
      ],
    ]
    return content
  }

  /// The session a tapped local notification opens, when its payload is
  /// one of ours and names a valid session.
  static func destination(in userInfo: [AnyHashable: Any]) -> NotificationDestination? {
    guard let payload = userInfo["opencode"] as? [String: Any], payload["v"] == nil,
          let serverKey = payload["serverKey"] as? String,
          let sessionID = payload["sessionID"] as? String else { return nil }
    let destination = NotificationDestination(serverKey: serverKey, sessionID: sessionID)
    return destination.isValid ? destination : nil
  }

  static func sessionID(in userInfo: [AnyHashable: Any]) -> String? {
    destination(in: userInfo)?.sessionID
  }

  static func post(_ event: InAppNotice.Event, key: String, serverKey: String) async {
    let request = UNNotificationRequest(
      identifier: "local|\(key)",
      content: content(for: event, serverKey: serverKey),
      trigger: nil
    )
    do {
      try await UNUserNotificationCenter.current().add(request)
    } catch {
      AppLog.app.debug("Local notification could not be posted")
    }
  }
}
