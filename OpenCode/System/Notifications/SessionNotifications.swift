import Dependencies
import Foundation
import UIKit
import UserNotifications

/// Where a tapped notification leads: a saved server and one of its sessions.
nonisolated struct NotificationDestination: Equatable, Sendable {
  var serverKey: String
  var sessionID: String

  var isValid: Bool {
    !serverKey.isEmpty && serverKey.utf8.count <= 512
      && sessionID.hasPrefix("ses") && sessionID.utf8.count <= 200
      && sessionID.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 95 }
  }
}

nonisolated enum NotificationPermission: Equatable, Sendable {
  case notDetermined, disabled, enabled
}

nonisolated struct NotificationPermissionClient: Sendable {
  var status: @Sendable () async -> NotificationPermission
  var request: @Sendable () async -> NotificationPermission
  var openSettings: @Sendable () async -> Bool
}

nonisolated extension NotificationPermissionClient: DependencyKey {
  static let liveValue = Self(
    status: { await SessionNotifications.shared.permissionStatus() },
    request: { await SessionNotifications.shared.requestPermission() },
    openSettings: {
      await Task { @MainActor in
        // The page it opens is where the badge can be turned on: look again
        // when the person is back.
        SessionNotifications.shared.refreshBadgeAuthorization()
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return false }
        return await ActiveScene.open(url)
      }.value
    }
  )
  static let testValue = Self(status: { .enabled }, request: { .enabled }, openSettings: { true })
}

/// What the app tells the notification center about the session on screen
/// and the icon badge. Notifications themselves are local: Home posts them
/// through `LocalNotificationsClient` while OpenCode is running.
nonisolated struct SessionNotificationsClient: Sendable {
  /// Adds the badge to a permission granted before the app asked for it.
  var includeBadges: @Sendable () async -> Void = {}
  /// Tells notifications which session is on screen so its own don't show.
  var setVisibleSession: @MainActor @Sendable (_ shown: Bool, _ sessionID: String?) -> Void = { _, _ in }
  /// Whether the drawer button can show In-App Notices' label.
  var setShowsDrawerLabel: @MainActor @Sendable (Bool) -> Void = { _ in }
}

nonisolated extension SessionNotificationsClient: DependencyKey {
  static let liveValue = Self(
    includeBadges: { await SessionNotifications.shared.includeBadges() },
    setVisibleSession: { shown, sessionID in
      let id = shown ? sessionID : nil
      if shown || SessionNotifications.shared.visibleSessionID == sessionID {
        SessionNotifications.shared.visibleSessionID = id
      }
    },
    setShowsDrawerLabel: { SessionNotifications.shared.showsDrawerLabel = $0 }
  )
  static let testValue = Self()
}

nonisolated extension DependencyValues {
  var notificationPermission: NotificationPermissionClient {
    get { self[NotificationPermissionClient.self] }
    set { self[NotificationPermissionClient.self] = newValue }
  }

  var sessionNotifications: SessionNotificationsClient {
    get { self[SessionNotificationsClient.self] }
    set { self[SessionNotificationsClient.self] = newValue }
  }
}

/// Permission, foreground presentation, and tap routing for local
/// notifications. Nothing here leaves the phone: a session event posts
/// through `LocalNotifications` and a tap routes back to its session.
@MainActor
final class SessionNotifications {
  static let shared = SessionNotifications()

  /// The session on screen while the app is in the foreground. Its own
  /// "finished" notifications aren't shown: you're already looking at it.
  var visibleSessionID: String?
  /// Whether the drawer button can show In-App Notices' label; beside an
  /// iPad's sidebar it can't, and banners show as with it Off.
  var showsDrawerLabel = true

  /// How a local notification arriving in the foreground shows.
  func presentation(for userInfo: [AnyHashable: Any]) -> UNNotificationPresentationOptions {
    DeliveredNotifications.presentation(
      sessionID: LocalNotifications.sessionID(in: userInfo),
      visibleSessionID: visibleSessionID,
      mode: InAppNoticeSettings.liveValue.mode().effective(showsDrawerLabel: showsDrawerLabel)
    )
  }

  var onOpen: (@MainActor (NotificationDestination) -> Void)? {
    didSet {
      if let onOpen, let pendingDestination {
        self.pendingDestination = nil
        onOpen(pendingDestination)
      }
    }
  }

  private var pendingDestination: NotificationDestination?
  private var authorizationTask: Task<Bool, Never>?

  private init() {
    // A scene coming back active is the one hint that the person changed the
    // badge's permission in Settings: look at it again next time. The app's
    // one instance keeps its observer for good.
    _ = NotificationCenter.default.addObserver(
      forName: UIScene.didActivateNotification, object: nil, queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.badgeAuthorization.refresh() }
    }
  }

  func permissionStatus() async -> NotificationPermission {
    let settings = await UNUserNotificationCenter.current().notificationSettings()
    switch settings.authorizationStatus {
    case .notDetermined: return .notDetermined
    case .authorized, .provisional, .ephemeral: return .enabled
    default: return .disabled
    }
  }

  func requestPermission() async -> NotificationPermission {
    if await permissionStatus() == .notDetermined {
      if authorizationTask == nil {
        authorizationTask = Task { [weak self] in
          defer { self?.authorizationTask = nil }
          return (try? await UNUserNotificationCenter.current().requestAuthorization(options: Self.authorizationOptions)) == true
        }
      }
      _ = await authorizationTask?.value
    }
    let status = await permissionStatus()
    // A prompt was answered: the badge's remembered answer is out of date.
    badgeAuthorization.refresh()
    return status
  }

  /// Alerts and sounds for finished runs, and the icon's badge for what
  /// Catch Up holds.
  nonisolated static let authorizationOptions: UNAuthorizationOptions = [.alert, .sound, .badge]

  private lazy var badgeAuthorization = BadgeAuthorization(
    settings: {
      let settings = await UNUserNotificationCenter.current().notificationSettings()
      return (settings.authorizationStatus, settings.badgeSetting)
    },
    request: { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: SessionNotifications.authorizationOptions) }
  )

  /// Adds the badge to a permission granted before the app asked for it
  /// (`BadgeAuthorization`).
  func includeBadges() async {
    await badgeAuthorization.include()
  }

  /// The notification center's badge answer may have changed.
  func refreshBadgeAuthorization() {
    badgeAuthorization.refresh()
  }

  /// Routes a tapped local notification to its session.
  func open(destination: NotificationDestination) {
    guard destination.isValid else { return }
    if let onOpen { onOpen(destination) } else { pendingDestination = destination }
  }
}

/// The notification center calls these on the main thread and its completion
/// handlers must be called there too: a `nonisolated async` variant finishes
/// on a background executor and UIKit aborts the launch (TestFlight 169).
final class NotificationAppDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }

  /// A quick action that launched the app arrives here; one tapped while it
  /// runs reaches `SystemSceneDelegate`.
  func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    if let action = options.shortcutItem?.systemAction {
      SystemActionInbox.shared.post(action)
    }
    // A window opened on a session (Multiple Windows on iPad).
    SceneWindows.noteConnecting(options.userActivities)
    let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    configuration.delegateClass = SystemSceneDelegate.self
    return configuration
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return completionHandler() }
    let request = response.notification.request
    // The share sheet's "sent" notification opens the session it sent to,
    // through the same router as links and quick actions.
    if let share = ShareConversation.destination(in: request.content.userInfo) {
      SystemActionInbox.shared.post(SystemAction(serverKey: share.serverKey, destination: .session(share.sessionID)))
      return completionHandler()
    }
    guard let destination = LocalNotifications.destination(in: request.content.userInfo) else { return completionHandler() }
    Task { @MainActor in
      defer { completionHandler() }
      SessionNotifications.shared.open(destination: destination)
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    // The one on screen doesn't notify. Other sessions do, as a banner, or,
    // while In-App Notices is on, only in Notification Center.
    let userInfo = notification.request.content.userInfo
    Task { @MainActor in
      completionHandler(SessionNotifications.shared.presentation(for: userInfo))
    }
  }
}
