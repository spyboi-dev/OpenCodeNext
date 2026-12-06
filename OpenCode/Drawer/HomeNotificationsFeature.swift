import ComposableArchitecture
import Foundation

@Reducer
struct HomeNotificationsFeature {
  @ObservableState
  struct Status: Equatable {
    /// Nil until this iPhone's permission has been read.
    var notificationPermission: NotificationPermission?
    var isRequestingNotifications = false
    var notificationSetupError: String?
  }

  @ObservableState
  struct State: Equatable {
    var server: OpenCodeServer
    var status = Status()
  }

  enum Action: Equatable {
    case notificationSettingsRequested
    case notificationPermissionLoaded(NotificationPermission)
    case enableNotificationsTapped
    case notificationPermissionRequested(NotificationPermission)
    case notificationSettingsOpened(Bool)
  }

  @Dependency(\.notificationPermission) var notificationPermission

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case .notificationSettingsRequested:
        return .run { send in
          await send(.notificationPermissionLoaded(await notificationPermission.status()))
        }

      case let .notificationPermissionLoaded(permission):
        state.status.notificationPermission = permission
        return .none

      case .enableNotificationsTapped:
        guard !state.status.isRequestingNotifications else { return .none }
        state.status.notificationSetupError = nil
        state.status.isRequestingNotifications = true
        if state.status.notificationPermission == .disabled || state.status.notificationPermission == .enabled {
          return .run { send in
            await send(.notificationSettingsOpened(await notificationPermission.openSettings()))
          }
        }
        return .run { send in
          await send(.notificationPermissionRequested(await notificationPermission.request()))
        }

      case let .notificationPermissionRequested(permission):
        state.status.isRequestingNotifications = false
        if permission == .notDetermined {
          state.status.notificationSetupError = "Couldn’t request permission. Try again."
        }
        return .send(.notificationPermissionLoaded(permission))

      case let .notificationSettingsOpened(opened):
        state.status.isRequestingNotifications = false
        if !opened { state.status.notificationSetupError = "Couldn’t open Settings. Open iOS Settings and choose Notifications → OpenCode." }
        return .none
      }
    }
  }
}

// Keep Home's public actions stable for AppFeature, views, and existing tests.
extension HomeFeature.Action.AllCasePaths {
  var notifications: AnyCasePath<HomeFeature.Action, HomeNotificationsFeature.Action> {
    AnyCasePath(
      embed: { action in
        switch action {
        case .notificationSettingsRequested: .notificationSettingsRequested
        case let .notificationPermissionLoaded(value): .notificationPermissionLoaded(value)
        case .enableNotificationsTapped: .enableNotificationsTapped
        case let .notificationPermissionRequested(value): .notificationPermissionRequested(value)
        case let .notificationSettingsOpened(value): .notificationSettingsOpened(value)
        }
      },
      extract: { action in
        switch action {
        case .notificationSettingsRequested: .notificationSettingsRequested
        case let .notificationPermissionLoaded(value): .notificationPermissionLoaded(value)
        case .enableNotificationsTapped: .enableNotificationsTapped
        case let .notificationPermissionRequested(value): .notificationPermissionRequested(value)
        case let .notificationSettingsOpened(value): .notificationSettingsOpened(value)
        default: nil
        }
      }
    )
  }
}
