import ComposableArchitecture
import Foundation

/// Export Project: fetch a guest project into a temporary
/// staging folder through the shared `FileOperations` engine,
/// verify the file count, then present the system share sheet
/// for the folder (Save to Files lets the user pick the
/// destination). No fixed app-folder destination is kept;
/// cancel or failure cleans the staging folder.
@Reducer
struct ExportProjectFeature {
  @ObservableState
  struct State: Equatable {
    var server: OpenCodeServer
    var projectName: String
    var guestPath: String
    var phase: Phase = .listing
    var totalFiles = 0
    var doneFiles = 0
    var totalBytes: Int64 = 0
    var currentName = ""
    var failure: String?
    var sharePresented = false
    @ObservationStateIgnored var plan: FileOperations.GuestPlan?
    @ObservationStateIgnored var stagingURL: URL?

    nonisolated enum Phase: Equatable, Sendable {
      case listing
      case copying
      case verifying
      case done
      case failed
      case cancelled
    }

    init(server: OpenCodeServer, project: OpenCodeProject) {
      self.server = server
      self.projectName = project.name
      self.guestPath = project.directory
    }

    var progress: Double {
      totalFiles > 0 ? Double(doneFiles) / Double(totalFiles) : 0
    }
  }

  enum Action: Equatable, Sendable {
    case task
    case listed(Result<FileOperations.GuestPlan, ExportFailure>)
    case progress(done: Int, name: String)
    case copied(Result<Int64, ExportFailure>)
    case verified(Result<Int, ExportFailure>)
    case cancelTapped
    case retryTapped
    case shareTapped
    case shareDismissed
    case dismissTapped
    case delegate(Delegate)

    @CasePathable
    enum Delegate: Equatable, Sendable {
      case dismissed
    }
  }

  nonisolated struct ExportFailure: Error, Equatable, Sendable {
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

      case .task:
        guard GuestPath(state.guestPath) != nil else {
          state.phase = .failed
          state.failure = "Couldn’t export project. That project folder can’t be exported."
          return .none
        }
        return list(&state)

      case let .listed(.success(plan)):
        state.plan = plan
        state.totalFiles = plan.files.count
        for skip in plan.skipped {
          ProjectTransfer.logExport("skipped \(skip)")
        }
        return copy(&state)

      case let .listed(.failure(failure)):
        state.phase = .failed
        state.failure = "Couldn’t export project. \(failure.message)"
        ProjectTransfer.logExport("listing failed \(failure.message)")
        return .none

      case let .progress(done, name):
        state.doneFiles = done
        state.currentName = name
        return .none

      case let .copied(.success(bytes)):
        state.totalBytes = bytes
        state.phase = .verifying
        let server = state.server
        guard let root = GuestPath(state.guestPath) else { return .none }
        return .run { send in
          do throws(FileBackendError) {
            let count = try await backend.fileCount(server, root)
            await send(.verified(.success(count)))
          } catch {
            await send(.verified(.failure(ExportFailure(message: error.message))))
          }
        }
        .cancellable(id: CancelID.work, cancelInFlight: true)

      case let .copied(.failure(failure)):
        cleanupStaging(&state)
        state.phase = .failed
        state.failure = "Couldn’t export project. \(failure.message)"
        ProjectTransfer.logExport("copy failed \(failure.message)")
        return .none

      case let .verified(.success(guestCount)):
        guard let staging = state.stagingURL, let plan = state.plan else {
          state.phase = .failed
          state.failure = "Couldn’t export project. The copy was lost."
          return .none
        }
        let localCount = (try? FileOperations.scanLocal(folder: staging))?.files.count ?? -1
        guard localCount == plan.files.count else {
          cleanupStaging(&state)
          state.phase = .failed
          state.failure = "Couldn’t export project. Copied \(localCount) of \(plan.files.count) files."
          ProjectTransfer.logExport("verify failed local=\(localCount) planned=\(plan.files.count) guest=\(guestCount)")
          return .none
        }
        ProjectTransfer.logExport("\(state.projectName) files=\(localCount) bytes=\(state.totalBytes)")
        state.phase = .done
        state.sharePresented = true
        haptics.play(.success)
        return .none

      case let .verified(.failure(failure)):
        cleanupStaging(&state)
        state.phase = .failed
        state.failure = "Couldn’t export project. \(failure.message)"
        return .none

      case .cancelTapped:
        cleanupStaging(&state)
        state.phase = .cancelled
        ProjectTransfer.logExport("cancelled \(state.projectName) done=\(state.doneFiles)/\(state.totalFiles)")
        return .cancel(id: CancelID.work)

      case .retryTapped:
        state.failure = nil
        state.doneFiles = 0
        return list(&state)

      case .shareTapped:
        state.sharePresented = true
        return .none

      case .shareDismissed:
        state.sharePresented = false
        return .none

      case .dismissTapped:
        cleanupStaging(&state)
        return .send(.delegate(.dismissed))
      }
    }
  }

  private func list(_ state: inout State) -> Effect<Action> {
    state.phase = .listing
    let server = state.server
    guard let root = GuestPath(state.guestPath) else { return .none }
    return .run { send in
      do throws(FileBackendError) {
        let plan = try await FileOperations.planGuestCopy(backend: backend, server: server, root: root)
        await send(.listed(.success(plan)))
      } catch {
        await send(.listed(.failure(ExportFailure(message: error.message))))
      }
    }
    .cancellable(id: CancelID.work, cancelInFlight: true)
  }

  private func copy(_ state: inout State) -> Effect<Action> {
    guard let plan = state.plan else { return .none }
    state.phase = .copying
    state.doneFiles = 0
    let server = state.server
    // Staging keeps the project's own folder name so the share
    // sheet saves it under that name.
    let staging = FileManager.default.temporaryDirectory
      .appendingPathComponent("opencode-export-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent(state.projectName, isDirectory: true)
    state.stagingURL = staging
    return .run { send in
      do throws(FileBackendError) {
        let outcome = try await FileOperations.copyGuestToLocal(
          backend: backend, server: server, plan: plan, destination: staging,
          fileCapBytes: ProjectTransfer.exportFileCapBytes
        ) { progress in
          await send(.progress(done: progress.doneFiles, name: progress.currentName))
          if progress.doneFiles > 0, progress.doneFiles % 100 == 0 {
            ProjectTransfer.logExport("copy \(progress.doneFiles)/\(progress.totalFiles)")
          }
        }
        await send(.copied(.success(outcome.bytes)))
      } catch {
        await send(.copied(.failure(ExportFailure(message: error.message))))
      }
    }
    .cancellable(id: CancelID.work, cancelInFlight: true)
  }

  private func cleanupStaging(_ state: inout State) {
    if let staging = state.stagingURL {
      do {
        try FileManager.default.removeItem(at: staging.deletingLastPathComponent())
      } catch {
        AppLog.app.notice("Export staging cleanup failed: \(error.localizedDescription)")
      }
      state.stagingURL = nil
    }
  }
}
