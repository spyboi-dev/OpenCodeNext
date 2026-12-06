import ComposableArchitecture
import SwiftUI

/// Settings → Notifications: this iPhone's local notifications and
/// in-app notices. Notifications are delivered on this device while
/// OpenCode is running; there is no push service.
struct NotificationSettingsView: View {
  let store: StoreOf<HomeFeature>
  @Shared(.inAppNoticeMode) private var noticeMode: InAppNoticeMode

  var body: some View {
    List {
      Section {
        HStack {
          Text("Allow Notifications")
          Spacer()
          Text(store.notificationPermission == .enabled ? "On" : "Off").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        if store.notificationPermission != .enabled {
          Button(store.notificationPermission == .disabled ? "Open iOS Settings" : "Turn On Notifications") {
            store.send(.enableNotificationsTapped)
          }
          .disabled(store.isRequestingNotifications)
        }
        if let error = store.notificationSetupError {
          Text(error).font(.footnote).foregroundStyle(.red)
        }
      } header: {
        Text("This \(ThisDevice.name)")
      } footer: {
        if store.notificationPermission == .disabled {
          Text("Notifications are off. Turn on Allow Notifications in iOS Settings.")
        } else {
          Text("Notifications are delivered on this \(ThisDevice.name) while OpenCode is running. They stop when the app is closed or suspended, and sessions that finish then do not notify later. Alerts keep working while Running in Background is on.")
        }
      }

      Section {
        SettingsMenuRow(
          "In-App Notices",
          value: noticeMode.title,
          selection: Binding(
            get: { noticeMode },
            set: { store.send(.settings(.inAppNoticeModeChanged($0))) }
          )
        ) {
          ForEach(InAppNoticeMode.allCases) { mode in
            Text(mode.title).tag(mode)
          }
        }
        .accessibilityIdentifier("experimental-in-app-notices")
      } footer: {
        Text("Names sessions needing your input or finishing at the drawer button.")
      }
    }
    .navigationTitle("Notifications")
    .screenName("Settings › Notifications")
    .navigationBarTitleDisplayMode(.inline)
    .task {
      store.send(.notificationSettingsRequested)
    }
  }
}
