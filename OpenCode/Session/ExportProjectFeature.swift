import ComposableArchitecture
import Foundation

/// Export Project: copy a guest project back into
/// `Documents/Projects` (Files › OpenCode › Projects) through
/// the shared `FileOperations` engine. The copy lands in a
/// temporary sibling first and swaps into place only after
/// its file count matches the plan, so a failed or cancelled
/// export never replaces the good phone copy.
@Reducer
struct ExportProjectFeature {
  @ObservableState
  struct State: Equatable {
    var server: OpenCodeServer
    var projectName: String
    var guestPath: String
    var phase: Phase = .checking
    var totalFiles = 0
    var doneFiles = 0
    var totalBytes: Int64 = 0
    var currentName = ""
    var failure: String?
    var exportedAt: Date?
    @ObservationStateIgnored var plan: FileOperations.GuestPlan?
    @ObservationStateIgnored var tempURL: URL?

    nonisolated enum Phase: Equatable, Sendable {
      case checking
      case confirmReplace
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

    var phoneCopyURL: URL {
      ProjectTransfer.phoneProjectsURL.appendingPathComponent(projectName, isDirectory: true)
    }

    var progress: Double {
      totalFiles > 0 ? Double(doneFiles) / Double(totalFiles) : 0
    }
  }

  enum Action: Equatable, Sendable {
    case task
    case replaceConfirmed
    case listed(Result<FileOperations.GuestPlan, ExportFailure>)
    case progress(done: Int, name: String)
    case copied(Result<Int64, ExportFailure>)
    case verified(Result<Int, ExportFailure>)
    case cancelTapped
    case retryTapped
    case delegate(Delegate)

    @CasePathable
    enum Delegate: Equatable, Sendable {
      case exported(String, Date)
    }
  }

  nonisolated struct ExportFailure: Error, Equatable, Sendable {
    var message: String
  }

  @Dependency(\.fileBackend) var backend
  @Dependency(\.haptics) var haptics
  @Dependency(\.date.now) var now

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
        if FileManager.default.fileExists(atPath: state.phoneCopyURL.path) {
          state.phase = .confirmReplace
          return .none
        }
        return list(&state)

      case .replaceConfirmed:
        ProjectTransfer.logExport("replace confirmed \(state.projectName)")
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
        cleanupTemp(&state)
        state.phase = .failed
        state.failure = "Couldn’t export project. \(failure.message)"
        ProjectTransfer.logExport("copy failed \(failure.message)")
        return .none

      case let .verified(.success(guestCount)):
        guard let temp = state.tempURL, let plan = state.plan else {
          state.phase = .failed
          state.failure = "Couldn’t export project. The copy was lost."
          return .none
        }
        let localCount = (try? FileOperations.scanLocal(folder: temp))?.files.count ?? -1
        guard localCount == plan.files.count else {
          cleanupTemp(&state)
          state.phase = .failed
          state.failure = "Couldn’t export project. Copied \(localCount) of \(plan.files.count) files; the copy in Files was left unchanged."
          ProjectTransfer.logExport("verify failed local=\(localCount) planned=\(plan.files.count) guest=\(guestCount)")
          return .none
        }
        do {
          let manager = FileManager.default
          try manager.createDirectory(at: ProjectTransfer.phoneProjectsURL, withIntermediateDirectories: true)
          if manager.fileExists(atPath: state.phoneCopyURL.path) {
            try manager.removeItem(at: state.phoneCopyURL)
          }
          try manager.moveItem(at: temp, to: state.phoneCopyURL)
        } catch {
          cleanupTemp(&state)
          state.phase = .failed
          state.failure = "Couldn’t export project. \(error.localizedDescription)"
          return .none
        }
        state.tempURL = nil
        let date = now
        state.exportedAt = date
        ProjectTransfer.recordExport(guestPath: state.guestPath, at: date)
        ProjectTransfer.logExport("\(state.projectName) files=\(localCount) bytes=\(state.totalBytes)")
        state.phase = .done
        haptics.play(.success)
        return .send(.delegate(.exported(state.guestPath, date)))

      case let .verified(.failure(failure)):
        cleanupTemp(&state)
        state.phase = .failed
        state.failure = "Couldn’t export project. \(failure.message)"
        return .none

      case .cancelTapped:
        cleanupTemp(&state)
        state.phase = .cancelled
        ProjectTransfer.logExport("cancelled \(state.projectName) done=\(state.doneFiles)/\(state.totalFiles)")
        return .cancel(id: CancelID.work)

      case .retryTapped:
        state.failure = nil
        state.doneFiles = 0
        return list(&state)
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
    let temp = ProjectTransfer.phoneProjectsURL
      .appendingPathComponent(".\(state.projectName).exporting-\(UUID().uuidString)", isDirectory: true)
    state.tempURL = temp
    return .run { send in
      do throws(FileBackendError) {
        let outcome = try await FileOperations.copyGuestToLocal(
          backend: backend, server: server, plan: plan, destination: temp,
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

  private func cleanupTemp(_ state: inout State) {
    if let temp = state.tempURL {
      do {
        try FileManager.default.removeItem(at: temp)
      } catch {
        AppLog.app.notice("Export temp cleanup failed: \(error.localizedDescription)")
      }
      state.tempURL = nil
    }
  }
}
