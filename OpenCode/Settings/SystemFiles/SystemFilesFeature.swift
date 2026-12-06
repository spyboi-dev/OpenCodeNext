import ComposableArchitecture
import Foundation

/// Settings › System Files: browse the whole guest filesystem,
/// opening in the agent folder (`/root/.config/opencode` —
/// serve runs as root). This reducer is a thin shell over the
/// file manager layers in `OpenCode/Files/`: `GuestPath`,
/// `FileEntry`, `FileBackend`, `DirectoryCache`,
/// `FileOperations`, and `TextBuffer`. No route or shell
/// knowledge lives here.
@Reducer
struct SystemFilesFeature {
  nonisolated enum Shortcut: String, CaseIterable, Equatable, Sendable {
    case skills, agents, config, data, home, projects, root

    var title: String {
      switch self {
      case .skills: "Skills"
      case .agents: "Agents"
      case .config: "Config"
      case .data: "Data"
      case .home: "Home"
      case .projects: "Projects"
      case .root: "Root"
      }
    }

    var path: GuestPath {
      switch self {
      case .skills: GuestPath("/root/.config/opencode/skills")!
      case .agents: GuestPath("/root/.config/opencode/agents")!
      case .config: GuestPath("/root/.config/opencode")!
      case .data: GuestPath("/root/.local/share/opencode")!
      case .home: .home
      case .projects: GuestPath("/home/termx/Projects")!
      case .root: .root
      }
    }
  }

  nonisolated static let landingPath = Shortcut.config.path

  /// Shortcut folders that list as empty before first use
  /// instead of failing.
  nonisolated static let emptyWhenMissing: Set<GuestPath> = [
    Shortcut.skills.path, Shortcut.agents.path, Shortcut.config.path,
    Shortcut.data.path, Shortcut.projects.path,
  ]

  nonisolated enum Route: Hashable, Sendable {
    case folder(GuestPath)
    case file(FileEntry)

    var folderPath: GuestPath? {
      if case let .folder(path) = self { return path }
      return nil
    }
  }

  nonisolated enum Listing: Equatable, Sendable {
    case loading
    case loaded([FileEntry])
    case failed(String)
  }

  /// One file opened from a listing: text loads into a
  /// `TextBuffer`; anything else previews from a temporary
  /// copy.
  @ObservableState
  struct OpenFile: Equatable, Sendable {
    var entry: FileEntry
    var phase: Phase = .loading
    var buffer: TextBuffer?
    var isEditing = false
    var isSaving = false
    var saveError: String?
    var previewURL: URL?
    var findQuery = ""

    nonisolated enum Phase: Equatable, Sendable {
      case loading
      case text
      case preview
      case tooLarge(String)
      case failed(String)
    }

    var isDirty: Bool { isEditing && (buffer?.isDirty ?? false) }
  }

  @ObservableState
  struct State: Equatable {
    var server: OpenCodeServer
    /// The folder stack under the stack root (`/`): back walks
    /// parents all the way to `/`.
    var routes: [Route] = SystemFilesFeature.routeChain(to: SystemFilesFeature.landingPath)
    var listings: [GuestPath: Listing] = [:]
    var sort: FileEntry.Sort = .name
    var openFile: OpenFile?
    /// Edit tapped from a row menu before the file loaded.
    var pendingEdit = false
    var prompt: Prompt?
    var deleteTarget: FileEntry?
    var importState: ImportState?
    var shareURL: URL?
    var actionError: String?
    var isMutating = false
    @ObservationStateIgnored var cache: DirectoryCache?

    nonisolated enum Prompt: Equatable, Sendable {
      case newFolder(parent: GuestPath)
      case newFile(parent: GuestPath)
      case rename(FileEntry)
    }

    nonisolated struct ImportState: Equatable, Sendable {
      var total: Int
      var done: Int = 0
      var currentName = ""
    }

    init(server: OpenCodeServer) {
      self.server = server
    }

    var currentPath: GuestPath {
      routes.last(where: { $0.folderPath != nil })?.folderPath ?? .root
    }

    func entries(in path: GuestPath) -> [FileEntry] {
      guard case let .loaded(entries) = listings[path] else { return [] }
      return FileEntry.sorted(entries, by: sort)
    }
  }

  enum Action: Equatable, Sendable {
    case routesChanged([Route])
    case jumpTo(GuestPath)
    case folderAppeared(GuestPath)
    case refreshTapped(GuestPath)
    case listed(GuestPath, Result<[FileEntry], FileBackendError>)
    case statsFilled(GuestPath, [FileEntry])
    case sortChanged(FileEntry.Sort)
    case fileAppeared(FileEntry)
    case fileLoaded(Result<FileContent, FileBackendError>)
    case editTapped
    case draftChanged(String)
    case findQueryChanged(String)
    case findNextTapped
    case findPreviousTapped
    case saveTapped
    case saved(Result<Bool, FileBackendError>)
    case fileClosed
    case newFolderTapped(GuestPath)
    case newFileTapped(GuestPath)
    case renameTapped(FileEntry)
    case promptSubmitted(String)
    case promptDismissed
    case mutationFinished(Result<MutationOutcome, FileBackendError>)
    case deleteTapped(FileEntry)
    case deleteConfirmed
    case deleteDismissed
    case copyPathTapped(FileEntry)
    case importPicked(folder: GuestPath, [URL])
    case importProgress(done: Int, name: String)
    case importFinished(Result<Int, FileBackendError>)
    case importCancelled
    case shareTapped(FileEntry)
    case shareReady(Result<URL, FileBackendError>)
    case shareDismissed
    case actionErrorDismissed
  }

  nonisolated enum FileContent: Equatable, Sendable {
    case buffer(TextBuffer)
    case preview(URL)
  }

  nonisolated struct MutationOutcome: Equatable, Sendable {
    var refreshPath: GuestPath
    var openEntry: FileEntry?
    var renamedFrom: GuestPath?
    var renamedTo: GuestPath?
  }

  @Dependency(\.fileBackend) var backend
  @Dependency(\.haptics) var haptics
  @Dependency(\.pasteboard) var pasteboard

  nonisolated private enum CancelID: Hashable { case load(GuestPath), file, mutation, importFiles, share }

  /// The route stack that lands on `path`: every ancestor
  /// below `/`, so back walks parents one by one.
  nonisolated static func routeChain(to path: GuestPath) -> [Route] {
    var chain: [Route] = []
    var current = GuestPath.root
    for part in path.components {
      guard let next = current.appending(part) else { break }
      chain.append(.folder(next))
      current = next
    }
    return chain
  }

  /// Path-bar segments for `path`, root first.
  nonisolated static func segments(of path: GuestPath) -> [(title: String, path: GuestPath)] {
    var segments: [(String, GuestPath)] = [("/", .root)]
    var current = GuestPath.root
    for part in path.components {
      guard let next = current.appending(part) else { break }
      segments.append((part, next))
      current = next
    }
    return segments
  }

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case let .routesChanged(routes):
        state.routes = routes
        if !routes.contains(where: { if case .file = $0 { return true }; return false }) {
          state.openFile = nil
          state.pendingEdit = false
        }
        return .none

      case let .jumpTo(path):
        state.routes = Self.routeChain(to: path)
        state.openFile = nil
        return .none

      case let .folderAppeared(path):
        guard state.listings[path] == nil else { return .none }
        return load(path, &state)

      case let .refreshTapped(path):
        return load(path, &state, force: true)

      case let .listed(path, .success(entries)):
        state.listings[path] = .loaded(entries)
        // Sizes fill lazily through the cache, off the list's
        // critical path.
        let cache = cache(&state)
        return .run { send in
          let filled = await cache.fillStats(path)
          await send(.statsFilled(path, filled))
        }

      case let .listed(path, .failure(error)):
        if Self.emptyWhenMissing.contains(path) {
          state.listings[path] = .loaded([])
        } else {
          state.listings[path] = .failed("Couldn’t load files. \(error.message)")
        }
        return .none

      case let .statsFilled(path, entries):
        if case .loaded = state.listings[path] {
          state.listings[path] = .loaded(entries)
        }
        return .none

      case let .sortChanged(sort):
        state.sort = sort
        return .none

      case let .fileAppeared(entry):
        state.openFile = OpenFile(entry: entry)
        let server = state.server
        return .run { send in
          do throws(FileBackendError) {
            if entry.looksLikeText {
              let buffer = try await TextBuffer.load(backend: backend, server: server, path: entry.path)
              await send(.fileLoaded(.success(.buffer(buffer))))
            } else {
              let data = try await backend.read(server, entry.path, 25_000_000)
              let url = try Self.writePreview(data, name: entry.name)
              await send(.fileLoaded(.success(.preview(url))))
            }
          } catch {
            await send(.fileLoaded(.failure(error)))
          }
        }
        .cancellable(id: CancelID.file, cancelInFlight: true)

      case let .fileLoaded(.success(.buffer(buffer))):
        state.openFile?.phase = .text
        state.openFile?.buffer = buffer
        if state.pendingEdit {
          state.pendingEdit = false
          state.openFile?.isEditing = true
        }
        return .none

      case let .fileLoaded(.success(.preview(url))):
        state.openFile?.phase = .preview
        state.openFile?.previewURL = url
        return .none

      case let .fileLoaded(.failure(error)):
        if case .tooLarge = error {
          state.openFile?.phase = .tooLarge(error.message)
        } else {
          state.openFile?.phase = .failed("Couldn’t open file. \(error.message)")
        }
        return .none

      case .editTapped:
        if state.openFile?.buffer != nil {
          state.openFile?.isEditing = true
        } else {
          state.pendingEdit = true
        }
        state.openFile?.saveError = nil
        return .none

      case let .draftChanged(draft):
        state.openFile?.buffer?.text = draft
        return .none

      case let .findQueryChanged(query):
        state.openFile?.findQuery = query
        state.openFile?.buffer?.setFindQuery(query)
        return .none

      case .findNextTapped:
        state.openFile?.buffer?.findNext()
        return .none

      case .findPreviousTapped:
        state.openFile?.buffer?.findPrevious()
        return .none

      case .saveTapped:
        guard var file = state.openFile, file.isDirty, !file.isSaving, let buffer = file.buffer else { return .none }
        file.isSaving = true
        file.saveError = nil
        state.openFile = file
        let server = state.server
        let cache = cache(&state)
        return .run { send in
          do throws(FileBackendError) {
            try await backend.write(server, buffer.path, Data(buffer.text.utf8))
            await cache.invalidate(buffer.path.parent)
            await send(.saved(.success(true)))
          } catch {
            await send(.saved(.failure(error)))
          }
        }
        .cancellable(id: CancelID.mutation, cancelInFlight: true)

      case .saved(.success):
        state.openFile?.isSaving = false
        state.openFile?.isEditing = false
        if var buffer = state.openFile?.buffer {
          // The save landed; mark the buffer clean locally.
          buffer = TextBuffer(path: buffer.path, text: buffer.text)
          buffer.setFindQuery(state.openFile?.findQuery ?? "")
          state.openFile?.buffer = buffer
        }
        haptics.play(.success)
        if let parent = state.openFile?.entry.path.parent {
          return load(parent, &state, force: true)
        }
        return .none

      case let .saved(.failure(error)):
        state.openFile?.isSaving = false
        state.openFile?.saveError = "Couldn’t save file. \(error.message)"
        haptics.play(.error)
        return .none

      case .fileClosed:
        state.openFile = nil
        state.pendingEdit = false
        return .cancel(id: CancelID.file)

      case let .newFolderTapped(parent):
        state.prompt = .newFolder(parent: parent)
        return .none

      case let .newFileTapped(parent):
        state.prompt = .newFile(parent: parent)
        return .none

      case let .renameTapped(entry):
        if entry.path.isProtectedTopLevel {
          state.actionError = "That folder can’t be renamed."
          return .none
        }
        state.prompt = .rename(entry)
        return .none

      case .promptDismissed:
        state.prompt = nil
        return .none

      case let .promptSubmitted(rawName):
        guard let prompt = state.prompt else { return .none }
        state.prompt = nil
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GuestPath.isValidComponent(name) else {
          state.actionError = "That name can’t be used."
          return .none
        }
        state.isMutating = true
        let server = state.server
        let cache = cache(&state)
        return .run { send in
          do throws(FileBackendError) {
            switch prompt {
            case let .newFolder(parent):
              guard let path = parent.appending(name) else { throw FileBackendError.server(status: nil, message: "That path can’t be used.") }
              try await backend.mkdir(server, path)
              // A new project folder gets its Files mirror.
              ProjectTransfer.mirrorCreatedProject(guestPath: path.rawValue)
              await cache.invalidate(parent)
              await send(.mutationFinished(.success(MutationOutcome(refreshPath: parent, openEntry: nil))))
            case let .newFile(parent):
              guard let path = parent.appending(name) else { throw FileBackendError.server(status: nil, message: "That path can’t be used.") }
              try await backend.write(server, path, Data())
              await cache.invalidate(parent)
              let entry = FileEntry(path: path, kind: .file, size: 0, modifiedAt: Date())
              await send(.mutationFinished(.success(MutationOutcome(refreshPath: parent, openEntry: entry))))
            case let .rename(entry):
              guard let path = entry.path.parent.appending(name), path != entry.path else {
                throw FileBackendError.server(status: nil, message: "That name can’t be used.")
              }
              try await backend.rename(server, entry.path, path)
              await cache.invalidate(entry.path.parent, includeChildren: true)
              await send(.mutationFinished(.success(MutationOutcome(refreshPath: entry.path.parent, openEntry: nil, renamedFrom: entry.path, renamedTo: path))))
            }
          } catch {
            await send(.mutationFinished(.failure(error)))
          }
        }
        .cancellable(id: CancelID.mutation, cancelInFlight: true)

      case let .mutationFinished(.success(outcome)):
        state.isMutating = false
        haptics.play(.success)
        if let from = outcome.renamedFrom, let to = outcome.renamedTo {
          state.routes = state.routes.map { route in
            if case var .file(entry) = route, entry.path == from {
              entry.path = to
              return .file(entry)
            }
            return route
          }
          if state.openFile?.entry.path == from {
            state.openFile?.entry.path = to
            state.openFile?.buffer?.path = to
          }
        }
        var effects: [Effect<Action>] = [load(outcome.refreshPath, &state, force: true)]
        if let entry = outcome.openEntry {
          state.routes.append(.file(entry))
          effects.append(.send(.fileAppeared(entry)))
        }
        return .merge(effects)

      case let .mutationFinished(.failure(error)):
        state.isMutating = false
        state.actionError = "Couldn’t complete that. \(error.message)"
        haptics.play(.error)
        return .none

      case let .deleteTapped(entry):
        if entry.path.isProtectedTopLevel {
          state.actionError = "That folder can’t be deleted."
          return .none
        }
        state.deleteTarget = entry
        return .none

      case .deleteDismissed:
        state.deleteTarget = nil
        return .none

      case .deleteConfirmed:
        guard let entry = state.deleteTarget else { return .none }
        state.deleteTarget = nil
        state.isMutating = true
        let server = state.server
        let cache = cache(&state)
        return .run { send in
          do throws(FileBackendError) {
            try await backend.delete(server, entry.path)
            await cache.invalidate(entry.path.parent, includeChildren: true)
            await send(.mutationFinished(.success(MutationOutcome(refreshPath: entry.path.parent, openEntry: nil))))
          } catch {
            await send(.mutationFinished(.failure(error)))
          }
        }
        .cancellable(id: CancelID.mutation, cancelInFlight: true)

      case let .copyPathTapped(entry):
        haptics.play(.tap)
        let path = entry.path.rawValue
        return .run { _ in await pasteboard.setString(path) }

      case let .importPicked(folder, urls):
        guard !urls.isEmpty else { return .none }
        state.importState = State.ImportState(total: urls.count)
        let server = state.server
        let cache = cache(&state)
        return .run { send in
          do throws(FileBackendError) {
            let outcome = try await FileOperations.copyLocalFilesToGuest(
              backend: backend, server: server, files: urls, guestFolder: folder
            ) { progress in
              await send(.importProgress(done: progress.doneFiles, name: progress.currentName))
            }
            await cache.invalidate(folder)
            await send(.importFinished(.success(outcome.files)))
          } catch {
            await send(.importFinished(.failure(error)))
          }
        }
        .cancellable(id: CancelID.importFiles, cancelInFlight: true)

      case let .importProgress(done, name):
        state.importState?.done = done
        state.importState?.currentName = name
        return .none

      case .importFinished(.success):
        state.importState = nil
        haptics.play(.success)
        return load(state.currentPath, &state, force: true)

      case let .importFinished(.failure(error)):
        state.importState = nil
        state.actionError = "Couldn’t import file. \(error.message)"
        haptics.play(.error)
        return load(state.currentPath, &state, force: true)

      case .importCancelled:
        state.importState = nil
        return .merge(.cancel(id: CancelID.importFiles), load(state.currentPath, &state, force: true))

      case let .shareTapped(entry):
        let server = state.server
        return .run { send in
          do throws(FileBackendError) {
            let data = try await backend.read(server, entry.path, 200_000_000)
            let url = try Self.writePreview(data, name: entry.name)
            await send(.shareReady(.success(url)))
          } catch {
            await send(.shareReady(.failure(error)))
          }
        }
        .cancellable(id: CancelID.share, cancelInFlight: true)

      case let .shareReady(.success(url)):
        state.shareURL = url
        return .none

      case let .shareReady(.failure(error)):
        state.actionError = "Couldn’t share file. \(error.message)"
        return .none

      case .shareDismissed:
        state.shareURL = nil
        return .none

      case .actionErrorDismissed:
        state.actionError = nil
        return .none
      }
    }
  }

  private func cache(_ state: inout State) -> DirectoryCache {
    if let cache = state.cache { return cache }
    let cache = DirectoryCache(backend: backend, server: state.server)
    state.cache = cache
    return cache
  }

  private func load(_ path: GuestPath, _ state: inout State, force: Bool = false) -> Effect<Action> {
    state.listings[path] = .loading
    let cache = cache(&state)
    return .run { send in
      do throws(FileBackendError) {
        let listing = try await cache.listing(path, force: force)
        await send(.listed(path, .success(listing.entries)))
      } catch {
        await send(.listed(path, .failure(error)))
      }
    }
    .cancellable(id: CancelID.load(path), cancelInFlight: true)
  }

  nonisolated private static func writePreview(_ data: Data, name: String) throws(FileBackendError) -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-system-files", isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let url = folder.appendingPathComponent(name.isEmpty ? "file" : name)
      try data.write(to: url, options: .atomic)
      return url
    } catch {
      throw FileBackendError.server(status: nil, message: "The file couldn’t be prepared.")
    }
  }
}
