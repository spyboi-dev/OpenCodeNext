import Foundation

/// Layer 4 of the in-app file manager: directory listings
/// cached by path with a generation counter. Mutations
/// invalidate the affected directories; stat facts fill lazily
/// for rows that lack them, with in-flight dedupe so one
/// folder never stats twice at once.
actor DirectoryCache: Equatable {
  /// Identity only: the cache lives in ignored reducer state,
  /// so equality never compares contents.
  nonisolated static func == (lhs: DirectoryCache, rhs: DirectoryCache) -> Bool {
    lhs === rhs
  }
  nonisolated struct Listing: Equatable, Sendable {
    var entries: [FileEntry]
    var generation: Int
  }

  private let backend: FileBackend
  private let server: OpenCodeServer
  private var listings: [GuestPath: Listing] = [:]
  private var generation = 0
  private var statInFlight: [GuestPath: Task<[GuestPath: FileStat], Never>] = [:]
  private var listInFlight: [GuestPath: Task<[FileEntry], any Error>] = [:]

  init(backend: FileBackend, server: OpenCodeServer) {
    self.backend = backend
    self.server = server
  }

  /// The cached listing, or a fresh one. `force` re-lists
  /// (pull-to-refresh). Concurrent loads of one folder share
  /// one backend call.
  func listing(_ path: GuestPath, force: Bool = false) async throws(FileBackendError) -> Listing {
    if !force, let cached = listings[path] { return cached }
    if let inFlight = listInFlight[path] {
      do { return Listing(entries: try await inFlight.value, generation: generation) }
      catch let error as FileBackendError { throw error }
      catch { throw FileBackendError.server(status: nil, message: error.localizedDescription) }
    }
    let backend = backend
    let server = server
    let task = Task { try await backend.list(server, path) }
    listInFlight[path] = task
    do {
      let entries = try await task.value
      listInFlight[path] = nil
      generation += 1
      let listing = Listing(entries: entries, generation: generation)
      listings[path] = listing
      return listing
    } catch let error as FileBackendError {
      listInFlight[path] = nil
      throw error
    } catch {
      listInFlight[path] = nil
      throw FileBackendError.server(status: nil, message: error.localizedDescription)
    }
  }

  func cached(_ path: GuestPath) -> Listing? {
    listings[path]
  }

  /// Drops one folder's listing (and, for a rename or delete,
  /// its children's). The next read re-lists.
  func invalidate(_ path: GuestPath, includeChildren: Bool = false) {
    listings[path] = nil
    generation += 1
    if includeChildren {
      for key in listings.keys where key.isUnder(path) {
        listings[key] = nil
      }
    }
  }

  func invalidateAll() {
    listings.removeAll()
    generation += 1
  }

  /// Fills size/modified/mode/owner for entries that lack them
  /// and merges the facts into the cached listing. Returns the
  /// merged entries. One stat pass per folder at a time.
  func fillStats(_ path: GuestPath) async -> [FileEntry] {
    guard let listing = listings[path] else { return [] }
    let missing = listing.entries.filter { $0.size == nil || $0.modifiedAt == nil }
    guard !missing.isEmpty else { return listing.entries }
    let stats: [GuestPath: FileStat]
    if let inFlight = statInFlight[path] {
      stats = await inFlight.value
    } else {
      let backend = backend
      let server = server
      let paths = missing.map(\.path)
      let task = Task { await backend.stat(server, paths) }
      statInFlight[path] = task
      stats = await task.value
      statInFlight[path] = nil
    }
    guard var current = listings[path] else { return listing.entries }
    current.entries = current.entries.map { entry in
      guard let stat = stats[entry.path] else { return entry }
      var entry = entry
      entry.size = entry.size ?? stat.size
      entry.modifiedAt = entry.modifiedAt ?? stat.modifiedAt
      entry.mode = entry.mode ?? stat.mode
      entry.owner = entry.owner ?? stat.owner
      return entry
    }
    listings[path] = current
    return current.entries
  }
}
