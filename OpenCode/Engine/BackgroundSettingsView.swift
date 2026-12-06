import SwiftUI

/// Settings → Running in Background: whether the engine keeps running
/// when OpenCode leaves the foreground, and the location permission
/// that makes it possible.
struct BackgroundSettingsView: View {
  @EnvironmentObject private var keepAlive: BackgroundKeepAlive

  var body: some View {
    List {
      Section {
        Toggle(
          "Running in Background",
          isOn: Binding(
            get: { keepAlive.isEnabled },
            set: { keepAlive.setEnabled($0) }
          )
        )
        .accessibilityIdentifier("settings-background-toggle")
        LabeledContent("Status", value: keepAlive.statusText)
        LabeledContent("Location Permission", value: keepAlive.permissionStatusText)
        if let reason = keepAlive.offReason {
          Text(reason)
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        if keepAlive.showsSettingsLink {
          Button("Open iOS Settings") { keepAlive.openSettings() }
        }
      } footer: {
        Text("Uses low-precision location to keep the engine running in the background. Your location is never stored or shared. iOS can still close OpenCode when memory is tight.")
      }
    }
    .navigationTitle("Running in Background")
    .screenName("Settings › Running in Background")
    .navigationBarTitleDisplayMode(.inline)
  }
}
