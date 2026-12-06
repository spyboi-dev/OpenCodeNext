import Dependencies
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
  /// Real download numbers for the startup window: bytes and parts
  /// from the installer, zero outside a download.
  @Published private(set) var downloadBytesReceived: Int64 = 0
  @Published private(set) var downloadBytesTotal: Int64 = 0
  @Published private(set) var downloadPart: Int = 0
  @Published private(set) var downloadPartTotal: Int = 0
  /// The pending update's download size; the startup window
  /// names it.
  @Published private(set) var updateDownloadBytes: Int64 = 0

  private let engine = OCEngine.shared()
  @Dependency(\.pasteboard) private var pasteboard
  private var stateToken: Any?
  private var started = false
  private var startInFlight = false
  private var installInFlight = false

  var gateVisible: Bool { phase != .running }
  var isRunning: Bool { phase == .running }

  private init() {}

  isolated deinit {
    engine.removeStateChangeObserver(stateToken)
  }

  func start() {
    guard !started else { return }
    started = true
    OCCrashLogInstallEarly()
    seedLocalServer()
    engine.appendLogSync("Engine host: app launch, official shell build")
    stateToken = engine.addStateChangeObserver { [weak self] _ in
      Task { @MainActor in self?.drive() }
    }
    engine.serveProgressDidChange = { [weak self] progress, status in
      Task { @MainActor in
        guard let self else { return }
        if self.phase == .starting || self.phase == .installing {
          self.progress = progress
          if let status, !status.isEmpty { self.statusText = status }
          // The tools download reports its bytes through the
          // engine while starting; surface them so the
          // startup window shows MB progress, not a bare
          // percent.
          if self.phase == .starting {
            self.downloadBytesReceived = self.engine.toolsDownloadBytesReceived
            self.downloadBytesTotal = self.engine.toolsDownloadBytesTotal
          }
        }
      }
    }
    engine.refreshState()
    drive()
    syncBackgroundKeepAlive()
  }

  func handleScenePhase(_ phase: ScenePhase) {
    BackgroundKeepAlive.shared.setForeground(phase == .active)
    switch phase {
    case .background:
      if BackgroundKeepAlive.shared.isKeepingAlive {
        // The guest keeps running; only its GPU requests hold until
        // the app returns. Serve and the localhost proxy stay up.
        OCKernGlue.shared().guestEnterBackground(true)
      } else {
        OCCrashLogMarkCleanShutdown()
        // Quiesce the guest so the return resumes a settled guest
        // instead of probing a half-suspended one.
        OCKernGlue.shared().guestEnterBackground(false)
      }
    case .active:
      OCKernGlue.shared().parkGuestView()
      // Resume first (a no-op when the guest never quiesced), then
      // re-probe the server and rebind bridges if the probe fails:
      // sockets can die across suspension even when the process
      // lived, with or without keep-alive.
      OCKernGlue.shared().guestEnterForeground { [weak self] _ in
        Task { @MainActor in
          guard let self else { return }
          self.engine.handleForegroundReturn()
          if self.started, self.phase != .running, self.phase != .updateAvailable {
            self.drive()
          }
        }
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
    syncBackgroundKeepAlive()
  }

  /// Whether the failure on screen came from installing the
  /// system image: Try Again resumes the install from its
  /// furthest verified stage instead of booting into the same
  /// failure.
  var lastFailureWasInstall: Bool { engine.lastFailureWasInstall }

  /// Whether the failure on screen was delivering the tools:
  /// the startup window titles it "Couldn't download the
  /// tools" and Try Again re-enters delivery.
  var lastFailureWasTools: Bool { engine.lastFailureWasTools }

  func retryTapped() {
    if engine.lastFailureWasInstall {
      runInstall()
      return
    }
    phase = .starting
    statusText = "Starting"
    syncBackgroundKeepAlive()
    startEngine()
  }

  func engineLogText() -> String {
    engine.fullLogText()
  }

  func copyEngineLog() {
    let text = engine.fullLogText()
    Task { await pasteboard.setString(text) }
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
        updateDownloadBytes = engine.updateDownloadBytes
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
      phase = .failed(engine.lastFailureReason ?? engine.stateDescription)
    @unknown default:
      phase = .failed(engine.lastFailureReason ?? engine.stateDescription)
    }
    syncBackgroundKeepAlive()
  }

  /// Keep-alive may hold the process only while the engine is starting or
  /// running; every phase change re-checks that gate.
  private func syncBackgroundKeepAlive() {
    BackgroundKeepAlive.shared.setEngineActive(phase == .starting || phase == .running)
    if phase == .running {
      // The startup gate is done: the one-time location permission flow
      // may start now, in the foreground.
      BackgroundKeepAlive.shared.requestPermissionIfNeeded()
    }
  }

  private func startEngine() {
    guard !startInFlight else { return }
    startInFlight = true
    phase = .starting
    statusText = "Starting"
    syncBackgroundKeepAlive()
    engine.start { [weak self] started, error in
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
    downloadBytesReceived = 0
    downloadBytesTotal = 0
    downloadPart = 0
    downloadPartTotal = 0
    syncBackgroundKeepAlive()
    engine.runFirstLaunchSetup { [weak self] fraction, message, received, total, part, partTotal in
      Task { @MainActor in
        guard let self else { return }
        self.progress = fraction
        if !message.isEmpty { self.statusText = message }
        self.downloadBytesReceived = received
        self.downloadBytesTotal = total
        self.downloadPart = part
        self.downloadPartTotal = partTotal
      }
    } completion: { [weak self] done, error in
      Task { @MainActor in
        guard let self else { return }
        self.installInFlight = false
        if done {
          self.startEngine()
        } else {
          self.phase = .failed(error?.localizedDescription ?? "Couldn’t download the system image")
          self.syncBackgroundKeepAlive()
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

}
