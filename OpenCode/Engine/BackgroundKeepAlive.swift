import CoreLocation
import Foundation
import UIKit

/// Keeps the app process alive in the background so the on-phone engine
/// keeps answering and local notifications stay useful.
///
/// The mechanism is background location at the coarsest precision iOS
/// offers: fixes are discarded on arrival and are never read, stored, or
/// sent anywhere. Location updates run only while Running in Background
/// is on, the engine is starting or running, and Always location is
/// granted. Running in Background is on by default; the permission flow
/// starts once the engine is running in the foreground.
@MainActor
final class BackgroundKeepAlive: ObservableObject {
  static let shared = BackgroundKeepAlive()

  /// Running in Background. On by default; denied or downgraded location
  /// permission turns it off again.
  @Published private(set) var isEnabled: Bool
  @Published private(set) var authorizationStatus: CLAuthorizationStatus
  /// True while background location updates are actually running.
  @Published private(set) var isKeepingAlive = false
  /// Why Running in Background turned itself off, when permission did it.
  @Published private(set) var offReason: String?

  private static let enabledKey = "backgroundKeepAliveEnabled"
  private static let deniedReason = "Location permission is off. Turn it on in iOS Settings to run in the background."
  private static let downgradeReason = "Location is set to While Using the App. Choose Always in iOS Settings to run in the background."

  private let manager = CLLocationManager()
  private let delegate = BackgroundKeepAliveDelegate()
  private var engineActive = false
  private var isForeground = true
  private var permissionFlowStarted = false
  private var didRequestAlwaysUpgrade = false
  private var previousAuthorizationStatus: CLAuthorizationStatus

  private init() {
    isEnabled = UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    authorizationStatus = manager.authorizationStatus
    previousAuthorizationStatus = manager.authorizationStatus
    manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
    manager.distanceFilter = CLLocationDistanceMax
    manager.pausesLocationUpdatesAutomatically = false
    manager.allowsBackgroundLocationUpdates = false
    manager.delegate = delegate
    delegate.onAuthorizationChange = { status in
      Task { @MainActor in BackgroundKeepAlive.shared.authorizationChanged(status) }
    }
    if authorizationStatus == .denied || authorizationStatus == .restricted {
      turnOff(reason: Self.deniedReason)
    }
  }

  /// What background running is doing right now.
  var statusText: String {
    guard isEnabled else { return "Off" }
    switch authorizationStatus {
    case .authorizedAlways:
      return isKeepingAlive ? "On" : "On when the engine is running"
    case .authorizedWhenInUse:
      return "Needs Always location"
    case .notDetermined:
      return permissionFlowStarted ? "Waiting for permission" : "On when the engine is running"
    case .denied, .restricted:
      return "Off"
    @unknown default:
      return "Off"
    }
  }

  var permissionStatusText: String {
    switch authorizationStatus {
    case .authorizedAlways: "Always"
    case .authorizedWhenInUse: "While Using the App"
    case .denied: "Denied"
    case .restricted: "Restricted"
    case .notDetermined: "Not asked yet"
    @unknown default: "Unknown"
    }
  }

  var needsAlways: Bool {
    isEnabled && authorizationStatus == .authorizedWhenInUse
  }

  var showsSettingsLink: Bool {
    authorizationStatus == .denied || authorizationStatus == .restricted || needsAlways
  }

  func setEnabled(_ enabled: Bool) {
    guard enabled else {
      isEnabled = false
      UserDefaults.standard.set(false, forKey: Self.enabledKey)
      offReason = nil
      permissionFlowStarted = false
      didRequestAlwaysUpgrade = false
      stop()
      return
    }
    if authorizationStatus == .denied || authorizationStatus == .restricted {
      turnOff(reason: Self.deniedReason)
      return
    }
    isEnabled = true
    UserDefaults.standard.set(true, forKey: Self.enabledKey)
    offReason = nil
    didRequestAlwaysUpgrade = false
    permissionFlowStarted = true
    reconcile(requestPermissions: true)
  }

  /// Starts the one-time permission flow. The engine calls this when it
  /// reaches Running in the foreground, after the startup gate.
  func requestPermissionIfNeeded() {
    guard isEnabled, isForeground else { return }
    if !permissionFlowStarted {
      permissionFlowStarted = true
      reconcile(requestPermissions: true)
    }
  }

  /// The engine gate: keep-alive holds the process only while the engine
  /// is starting or running.
  func setEngineActive(_ active: Bool) {
    engineActive = active
    reconcile(requestPermissions: false)
  }

  func setForeground(_ foreground: Bool) {
    isForeground = foreground
    // The Always upgrade prompt can only appear in the foreground.
    reconcile(requestPermissions: foreground && permissionFlowStarted)
  }

  func openSettings() {
    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
    Task { await ActiveScene.open(url) }
  }

  private func authorizationChanged(_ status: CLAuthorizationStatus) {
    let previous = previousAuthorizationStatus
    authorizationStatus = status
    previousAuthorizationStatus = status
    if status == .denied || status == .restricted {
      turnOff(reason: Self.deniedReason)
      return
    }
    if previous == .authorizedAlways, status == .authorizedWhenInUse {
      turnOff(reason: Self.downgradeReason)
      return
    }
    reconcile(requestPermissions: permissionFlowStarted)
  }

  private func turnOff(reason: String) {
    isEnabled = false
    UserDefaults.standard.set(false, forKey: Self.enabledKey)
    offReason = reason
    permissionFlowStarted = false
    didRequestAlwaysUpgrade = false
    stop()
  }

  private func reconcile(requestPermissions: Bool) {
    if isEnabled, permissionFlowStarted, requestPermissions {
      switch authorizationStatus {
      case .notDetermined:
        manager.requestWhenInUseAuthorization()
      case .authorizedWhenInUse where isForeground && !didRequestAlwaysUpgrade:
        didRequestAlwaysUpgrade = true
        manager.requestAlwaysAuthorization()
      default:
        break
      }
    }
    let shouldKeepAlive = isEnabled && engineActive && authorizationStatus == .authorizedAlways
    if shouldKeepAlive {
      manager.allowsBackgroundLocationUpdates = true
      manager.startUpdatingLocation()
      isKeepingAlive = true
    } else {
      stop()
    }
  }

  private func stop() {
    manager.allowsBackgroundLocationUpdates = false
    manager.stopUpdatingLocation()
    isKeepingAlive = false
  }
}

/// Receives location callbacks so they can be thrown away: keep-alive
/// needs the process awake, never a position.
private final class BackgroundKeepAliveDelegate: NSObject, CLLocationManagerDelegate {
  var onAuthorizationChange: ((CLAuthorizationStatus) -> Void)?

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    onAuthorizationChange?(manager.authorizationStatus)
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    // Discarded: no fix is read, stored, or sent.
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    // A failed fix changes nothing; the next reconcile decides.
  }
}
