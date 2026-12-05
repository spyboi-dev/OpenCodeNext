import Foundation
import Sharing
import SwiftUI
import UIKit

/// Owns the on-phone engine for the app session: installs the system
/// image on first launch, boots it, starts the server on
/// 127.0.0.1:4096, and keeps the saved server pointed at it. The
/// startup gate (EngineStartupView) reads this; the rest of the app
/// only ever sees a connected local server.
@MainActor
final class EngineHost: ObservableObject {
  static let shared = EngineHost()

  enum Phase: Equatable {
    case installing
    case starting
    case updateAvailable
    case running
    case failed(String)
  }

  @Published private(set) var phase: Phase = .starting
  @Published private(set) var progress: Double = 0
  @Published private(set) var statusText: String = "Starting"
  @Published var gateDismissed = false

  private let engine = OCEngine.shared()
  private var stateToken: Any?
  private var started = false
  private var startInFlight = false
  private var installInFlight = false

  var gateVisible: Bool { phase != .running && !gateDismissed }
  var isRunning: Bool { phase == .running }

  private init() {}

  func start() {
    guard !started else { return }
    started = true
    OCCrashLogInstallEarly()
    seedLocalServer()
    disableVoice()
    engine.appendEngineLogSync("Engine host: app launch, official shell build")
    stateToken = engine.addStateChangeObserver { [weak self] _ in
      Task { @MainActor in self?.drive() }
    }
    engine.serveProgressDidChange = { [weak self] progress, status in
      Task { @MainActor in
        guard let self else { return }
        if self.phase == .starting || self.phase == .installing {
          self.progress = progress
          if let status, !status.isEmpty { self.statusText = status }
        }
      }
    }
    engine.refreshState()
    drive()
  }

  func handleScenePhase(_ phase: ScenePhase) {
    switch phase {
    case .background:
      OCCrashLogMarkCleanShutdown()
    case .active:
      OCKernGlue.shared().parkGuestView()
      if started, self.phase != .running, self.phase != .updateAvailable {
        drive()
      }
    default:
      break
    }
  }

  // MARK: - Gate actions

  func installTapped() {
    runInstall()
  }

  func updateTapped() {
    runInstall()
  }

  func startAsIsTapped() {
    engine.bootInstalledImageAsIs()
    phase = .starting
    statusText = "Starting"
  }

  func retryTapped() {
    phase = .starting
    statusText = "Starting"
    startEngine()
  }

  func continueTapped() {
    gateDismissed = true
  }

  func engineLogText() -> String {
    engine.fullLogText()
  }

  func copyEngineLog() {
    UIPasteboard.general.string = engine.fullLogText()
  }

  // MARK: - Localhost

  var localhostPorts: [Int] {
    OCLocalhostProxy.configuredPorts().map { $0.intValue }
  }

  var localhostListeningPorts: [Int] {
    OCKernGlue.shared().localhostAutoPorts().map { $0.intValue }
  }

  var localhostProxyRunning: Bool {
    OCKernGlue.shared().localhostProxyRunning()
  }

  func setLocalhostPorts(_ ports: [Int]) {
    OCLocalhostProxy.setConfiguredPorts(ports.map { NSNumber(value: $0) })
    OCKernGlue.shared().restartLocalhostProxy()
    objectWillChange.send()
  }

  // MARK: - Driving the engine

  private func drive() {
    switch engine.state {
    case .notInstalled:
      if !installInFlight { runInstall() }
    case .installing:
      phase = .installing
    case .installed, .stopped:
      if engine.updateAvailable {
        phase = .updateAvailable
        statusText = "Update available"
      } else if !engine.launchUpdateCheckInFlight {
        startEngine()
      } else {
        phase = .starting
        statusText = "Starting"
        // The launch update check settles on its own; re-drive shortly.
        Task { @MainActor in
          try? await Task.sleep(for: .seconds(1))
          self.drive()
        }
      }
    case .starting:
      phase = .starting
      if let status = engine.serveStatus, !status.isEmpty { statusText = status }
      progress = engine.serveProgress
    case .running:
      phase = .running
      progress = 1
      statusText = "Running"
      seedLocalServer()
      OCKernGlue.shared().parkGuestView()
    case .corePending:
      phase = .failed("The engine is not available in this build.")
    case .error:
      phase = .failed(engine.stateDescription)
    @unknown default:
      phase = .failed(engine.stateDescription)
    }
  }

  private func startEngine() {
    guard !startInFlight else { return }
    startInFlight = true
    phase = .starting
    statusText = "Starting"
    engine.startEngine { [weak self] started, error in
      Task { @MainActor in
        guard let self else { return }
        self.startInFlight = false
        if !started, self.engine.state != .running {
          self.phase = .failed(error?.localizedDescription ?? self.engine.stateDescription)
        }
        self.drive()
      }
    }
  }

  private func runInstall() {
    guard !installInFlight else { return }
    installInFlight = true
    phase = .installing
    statusText = "Downloading"
    progress = 0
    engine.runFirstLaunchSetup { [weak self] fraction, message in
      Task { @MainActor in
        guard let self else { return }
        self.progress = fraction
        if !message.isEmpty { self.statusText = message }
      }
    } completion: { [weak self] done, error in
      Task { @MainActor in
        guard let self else { return }
        self.installInFlight = false
        if done {
          self.startEngine()
        } else {
          self.phase = .failed(error?.localizedDescription ?? "Couldn't download the system image.")
        }
      }
    }
  }

  // MARK: - Saved server

  private func seedLocalServer() {
    let password = OCSettings.shared().ensureServerPassword()
    let local = OpenCodeServer(
      url: "http://127.0.0.1:4096",
      username: "opencode",
      password: password,
      name: "This iPhone"
    )
    @Shared(.savedServer) var savedServer
    @Shared(.savedServers) var savedServers
    $savedServer.withLock { $0 = local }
    $savedServers.withLock { servers in
      servers = [local] + servers.filter { $0.persistenceID != local.persistenceID }
    }
  }

  private func disableVoice() {
    @Shared(.voiceModeEnabled) var voiceModeEnabled
    $voiceModeEnabled.withLock { $0 = false }
  }
}
