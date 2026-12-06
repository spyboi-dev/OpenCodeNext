import ComposableArchitecture
import Foundation

/// Import Project: copy a folder from Files straight into the
/// guest at `/home/termx/Projects/<name>` and open it as a
/// project. The copy runs on the shared `FileOperations`
/// engine. One stage, manual copy only — nothing syncs and no
/// phone-side copy is kept.
@Reducer
struct ImportProjectFeature {
  @ObservableState
  struct State: Equatable {
    var server: OpenCodeServer
    var phase: Phase = .picking
    var folderName = ""
    var targetName = ""
    var totalFiles = 0
    var doneFiles = 0
    var totalBytes: Int64 = 0
    var currentName = ""
    var failure: String?
    var replaceChosen = false
    var guestPath: String?
    @ObservationStateIgnored var sourceURL: URL?
    @ObservationStateIgnored var scan: FileOperations.LocalScan?
    @ObservationStateIgnored var guestNames: Set<String> = []

    nonisolated enum Phase: Equatable, Sendable {
      case picking
      case downloading
      case scanning
      case collision
      case sizeWarning
      case copyingGuest
      case verifying
      case done
      case failed
      case cancelled
    }

    init(server: OpenCodeServer) {
      self.server = server
    }

    var progress: Double {
      totalFiles > 0 ? Double(doneFiles) / Double(totalFiles) : 0
    }
  }

  enum Action: Equatable, Sendable {
    case picked(URL)
    case downloadFinished(Result<Bool, ImportFailure>)
    case scanned(Result<ScanOutcome, ImportFailure>)
    case collisionChosen(replace: Bool)
    case sizeConfirmed
    case stageProgress(done: Int, name: String)
    case guestCopyFinished(Result<Bool, ImportFailure>)
    case verified(Result<Int, ImportFailure>)
    case cancelTapped
    case retryTapped
    case openTapped
    case delegate(Delegate)

    @CasePathable
    enum Delegate: Equatable, Sendable {
      case imported(String)
    }
  }

  nonisolated struct ScanOutcome: Equatable, Sendable {
    var scan: FileOperations.LocalScan
    var guestNames: Set<String>
  }

  nonisolated struct ImportFailure: Error, Equatable, Sendable {
    var message: String
  }

  @Dependency(\.fileBackend) var backend
  @Dependency(\.haptics) var haptics

  nonisolated private enum CancelID { case work }

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case .delegate:
        return .none

      case let .picked(url):
        state.sourceURL = url
        state.folderName = url.lastPathComponent
        state.targetName = url.lastPathComponent
        state.failure = nil
        ProjectTransfer.logImport("start \(url.lastPathComponent)")
        if Self.needsDownload(url) {
          state.phase = .downloading
          return .run { send in
            do {
              try await Self.download(url)
              await send(.downloadFinished(.success(true)))
            } catch {
              await send(.downloadFinished(.failure(ImportFailure(message: "Couldn’t download project. \(error.localizedDescription)"))))
            }
          }
          .cancellable(id: CancelID.work, cancelInFlight: true)
        }
        state.phase = .scanning
        return scan(state)

      case .downloadFinished(.success):
        state.phase = .scanning
        return scan(state)

      case let .downloadFinished(.failure(failure)):
        state.phase = .failed
        state.failure = failure.message
        ProjectTransfer.logImport("download failed \(failure.message)")
        return .none

      case let .scanned(.success(outcome)):
        state.scan = outcome.scan
        state.guestNames = outcome.guestNames
        state.totalFiles = outcome.scan.files.count
        state.totalBytes = outcome.scan.totalBytes
        for skip in outcome.scan.skipped {
          ProjectTransfer.logImport("skipped \(skip.path) (\(skip.reason))")
        }
        if outcome.guestNames.contains(state.folderName) {
          state.phase = .collision
          ProjectTransfer.logImport("collision \(state.folderName)")
          return .none
        }
        state.targetName = state.folderName
        state.replaceChosen = false
        if outcome.scan.totalBytes > ProjectTransfer.sizeWarningBytes {
          state.phase = .sizeWarning
          return .none
        }
        return copyToGuest(&state)

      case let .scanned(.failure(failure)):
        state.phase = .failed
        state.failure = failure.message
        ProjectTransfer.logImport("scan failed \(failure.message)")
        return .none

      case let .collisionChosen(replace):
        ProjectTransfer.logImport("collision choice \(replace ? "replace" : "keep both") \(state.folderName)")
        state.replaceChosen = replace
        state.targetName = replace
          ? state.folderName
          : ProjectTransfer.freeName(state.folderName, guestNames: state.guestNames)
        if state.totalBytes > ProjectTransfer.sizeWarningBytes {
          state.phase = .sizeWarning
          return .none
        }
        return copyToGuest(&state)

      case .sizeConfirmed:
        return copyToGuest(&state)

      case let .stageProgress(done, name):
        state.doneFiles = done
        state.currentName = name
        return .none

      case .guestCopyFinished(.success):
        state.phase = .verifying
        let server = state.server
        guard let guestRoot = GuestPath(ProjectTransfer.guestProjectsRoot)?.appending(state.targetName) else {
          state.phase = .failed
          state.failure = "Couldn’t import project. That path can’t be used."
          return .none
        }
        return .run { send in
          do throws(FileBackendError) {
            let count = try await backend.fileCount(server, guestRoot)
            await send(.verified(.success(count)))
          } catch {
            await send(.verified(.failure(ImportFailure(message: error.message))))
          }
        }
        .cancellable(id: CancelID.work, cancelInFlight: true)

      case let .guestCopyFinished(.failure(failure)):
        state.phase = .failed
        state.failure = "Couldn’t import project. \(failure.message)"
        ProjectTransfer.logImport("guest copy failed \(failure.message)")
        return .none

      case let .verified(.success(count)):
        let expected = state.scan?.files.count ?? state.totalFiles
        let guestPath = ProjectTransfer.guestProjectsRoot + "/" + state.targetName
        state.guestPath = guestPath
        ProjectTransfer.logImport("\(state.targetName) files=\(count) skipped=\(state.scan?.skipped.count ?? 0) bytes=\(state.totalBytes)")
        if count != expected {
          state.phase = .failed
          state.failure = "Couldn’t import project. The guest has \(count) of \(expected) files."
          return .none
        }
        state.phase = .done
        haptics.play(.success)
        return .none

      case let .verified(.failure(failure)):
        state.phase = .failed
        state.failure = "Couldn’t import project. \(failure.message)"
        return .none

      case .cancelTapped:
        state.phase = .cancelled
        ProjectTransfer.logImport("cancelled \(state.targetName) done=\(state.doneFiles)/\(state.totalFiles)")
        return .cancel(id: CancelID.work)

      case .retryTapped:
        state.failure = nil
        guard state.sourceURL != nil else {
          state.phase = .picking
          return .none
        }
        state.phase = .scanning
        return scan(state)

      case .openTapped:
        guard let guestPath = state.guestPath else { return .none }
        return .send(.delegate(.imported(guestPath)))
      }
    }
  }

  private func scan(_ state: State) -> Effect<Action> {
    guard let source = state.sourceURL else { return .none }
    let server = state.server
    return .run { send in
      do {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let scan = try FileOperations.scanLocal(folder: source)
        var guestNames: Set<String> = []
        if let projects = GuestPath(ProjectTransfer.guestProjectsRoot),
           let entries = try? await backend.list(server, projects) {
          guestNames = Set(entries.filter(\.isDirectory).map(\.name))
        }
        await send(.scanned(.success(ScanOutcome(scan: scan, guestNames: guestNames))))
      } catch {
        await send(.scanned(.failure(ImportFailure(message: error.localizedDescription))))
      }
    }
    .cancellable(id: CancelID.work, cancelInFlight: true)
  }

  private func copyToGuest(_ state: inout State) -> Effect<Action> {
    guard let source = state.sourceURL, let scan = state.scan,
          let guestRoot = GuestPath(ProjectTransfer.guestProjectsRoot)?.appending(state.targetName) else { return .none }
    state.phase = .copyingGuest
    state.doneFiles = 0
    let server = state.server
    let replace = state.replaceChosen
    return .run { send in
      let scoped = source.startAccessingSecurityScopedResource()
      defer { if scoped { source.stopAccessingSecurityScopedResource() } }
      do throws(FileBackendError) {
        _ = try await FileOperations.copyLocalToGuest(
          backend: backend, server: server, source: source, scan: scan,
          guestRoot: guestRoot, replace: replace
        ) { progress in
          await send(.stageProgress(done: progress.doneFiles, name: progress.currentName))
          if progress.doneFiles > 0, progress.doneFiles % 100 == 0 {
            ProjectTransfer.logImport("guest copy \(progress.doneFiles)/\(progress.totalFiles)")
          }
        }
        await send(.guestCopyFinished(.success(true)))
      } catch {
        await send(.guestCopyFinished(.failure(ImportFailure(message: error.message))))
      }
    }
    .cancellable(id: CancelID.work, cancelInFlight: true)
  }

  nonisolated static func needsDownload(_ url: URL) -> Bool {
    guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
          values.isUbiquitousItem == true else { return false }
    return values.ubiquitousItemDownloadingStatus != .current
  }

  nonisolated static func download(_ url: URL) async throws {
    try FileManager.default.startDownloadingUbiquitousItem(at: url)
    let deadline = ContinuousClock.now + .seconds(120)
    while ContinuousClock.now < deadline {
      let values = try url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
      if values.ubiquitousItemDownloadingStatus == .current { return }
      try await Task.sleep(for: .seconds(1))
    }
    throw CocoaError(.fileReadUnknown)
  }
}
