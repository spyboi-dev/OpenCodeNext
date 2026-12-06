import Foundation

/// Layer 5 of the in-app file manager: recursive copy, move,
/// and delete with progress and cancellation. One engine,
/// three callers: Import Project, Export Project, and System
/// Files' Import File. Skip rules: `.DS_Store` always;
/// symlinks skipped with a log line (file symlinks export
/// their target's content when the target stays inside the
/// copied tree).
nonisolated enum FileOperations {
  nonisolated struct Progress: Equatable, Sendable {
    var doneFiles: Int
    var totalFiles: Int
    var doneBytes: Int64
    var totalBytes: Int64
    var currentName: String
  }

  nonisolated struct Outcome: Equatable, Sendable {
    var files: Int
    var bytes: Int64
    var skipped: [String]
  }

  nonisolated enum ConflictPolicy: Equatable, Sendable {
    case replace
    case keepBoth
  }

  /// A folder on this iPhone, scanned for import.
  nonisolated struct LocalScan: Equatable, Sendable {
    struct File: Equatable, Sendable {
      var relativePath: String
      var size: Int64
    }

    var files: [File] = []
    var directories: [String] = []
    var skipped: [(path: String, reason: String)] = []
    var totalBytes: Int64 = 0

    static func == (lhs: LocalScan, rhs: LocalScan) -> Bool {
      lhs.files == rhs.files && lhs.directories == rhs.directories
        && lhs.skipped.map(\.path) == rhs.skipped.map(\.path) && lhs.totalBytes == rhs.totalBytes
    }
  }

  /// Walks a local folder: files, directories (empty ones
  /// included), and skips (`.DS_Store`, symlinks).
  static func scanLocal(folder: URL) throws -> LocalScan {
    let manager = FileManager.default
    var scan = LocalScan()
    let root = folder.standardizedFileURL
    guard let enumerator = manager.enumerator(
      at: root,
      includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey],
      options: []
    ) else {
      throw CocoaError(.fileReadUnknown)
    }
    for case let url as URL in enumerator {
      let relative = String(url.path.dropFirst(root.path.count + 1))
      let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
      if url.lastPathComponent == ".DS_Store" {
        scan.skipped.append((relative, ".DS_Store"))
        continue
      }
      if values.isSymbolicLink == true {
        scan.skipped.append((relative, "symlink"))
        if values.isDirectory == true { enumerator.skipDescendants() }
        continue
      }
      if values.isDirectory == true {
        scan.directories.append(relative)
      } else {
        let size = Int64(values.fileSize ?? 0)
        scan.files.append(LocalScan.File(relativePath: relative, size: size))
        scan.totalBytes += size
      }
    }
    scan.files.sort { $0.relativePath < $1.relativePath }
    scan.directories.sort()
    return scan
  }

  /// Copies a local folder into the guest: directories first
  /// (empty ones included), then files with progress. The
  /// caller owns collision naming; `guestRoot` is final.
  static func copyLocalToGuest(
    backend: FileBackend,
    server: OpenCodeServer,
    source: URL,
    scan: LocalScan,
    guestRoot: GuestPath,
    replace: Bool,
    progress: @escaping @Sendable (Progress) async -> Void
  ) async throws(FileBackendError) -> Outcome {
    if replace {
      try? await backend.delete(server, guestRoot)
    }
    try await backend.mkdir(server, guestRoot)
    for directory in scan.directories {
      guard let path = guestRoot.appending(relativePath: directory) else { continue }
      try await backend.mkdir(server, path)
    }
    var done = 0
    var bytes: Int64 = 0
    for file in scan.files {
      if Task.isCancelled { throw FileBackendError.cancelled }
      await progress(Progress(
        doneFiles: done, totalFiles: scan.files.count,
        doneBytes: bytes, totalBytes: scan.totalBytes,
        currentName: file.relativePath
      ))
      guard let guestPath = guestRoot.appending(relativePath: file.relativePath) else {
        throw FileBackendError.server(status: nil, message: "That path can’t be used: \(file.relativePath)")
      }
      let local = source.appendingPathComponent(file.relativePath)
      var finished = false
      do {
        for try await event in backend.upload(server, guestPath, local) {
          if case .finished = event { finished = true }
        }
      } catch let error as OpenCodeClientError {
        throw FileBackendError(error)
      } catch {
        throw FileBackendError.server(status: nil, message: error.localizedDescription)
      }
      guard finished else {
        throw FileBackendError.server(status: nil, message: "The server didn’t confirm \(file.relativePath).")
      }
      done += 1
      bytes += file.size
    }
    await progress(Progress(
      doneFiles: done, totalFiles: scan.files.count,
      doneBytes: bytes, totalBytes: scan.totalBytes,
      currentName: ""
    ))
    return Outcome(files: done, bytes: bytes, skipped: scan.skipped.map(\.path))
  }

  /// Copies local files into one guest folder (System Files'
  /// Import File).
  static func copyLocalFilesToGuest(
    backend: FileBackend,
    server: OpenCodeServer,
    files: [URL],
    guestFolder: GuestPath,
    progress: @escaping @Sendable (Progress) async -> Void
  ) async throws(FileBackendError) -> Outcome {
    var done = 0
    var bytes: Int64 = 0
    for url in files {
      if Task.isCancelled { throw FileBackendError.cancelled }
      await progress(Progress(
        doneFiles: done, totalFiles: files.count,
        doneBytes: bytes, totalBytes: 0,
        currentName: url.lastPathComponent
      ))
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      guard let guestPath = guestFolder.appending(url.lastPathComponent) else {
        throw FileBackendError.server(status: nil, message: "That path can’t be used.")
      }
      var finished = false
      do {
        for try await event in backend.upload(server, guestPath, url) {
          if case .finished = event { finished = true }
        }
      } catch let error as OpenCodeClientError {
        throw FileBackendError(error)
      } catch {
        throw FileBackendError.server(status: nil, message: error.localizedDescription)
      }
      guard finished else {
        throw FileBackendError.server(status: nil, message: "The server didn’t confirm \(url.lastPathComponent).")
      }
      done += 1
      bytes += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    return Outcome(files: done, bytes: bytes, skipped: [])
  }

  /// One guest file planned for export.
  nonisolated struct PlannedFile: Equatable, Sendable {
    var relativePath: String
    var guestPath: GuestPath
  }

  nonisolated struct GuestPlan: Equatable, Sendable {
    var files: [PlannedFile] = []
    var directories: [String] = []
    var skipped: [String] = []
  }

  /// Recursive guest listing for export: every file to copy,
  /// every directory to recreate. `.DS_Store` is skipped;
  /// directory symlinks are skipped; file symlinks export
  /// their target's content when the target stays inside the
  /// tree.
  static func planGuestCopy(
    backend: FileBackend,
    server: OpenCodeServer,
    root: GuestPath
  ) async throws(FileBackendError) -> GuestPlan {
    let symlinks = await backend.symlinks(server, root)
    var plan = GuestPlan()
    var queue = [root]
    while let folder = queue.first {
      queue.removeFirst()
      let entries = try await backend.list(server, folder)
      for entry in entries {
        guard let relative = entry.path.relative(to: root) else { continue }
        if entry.name == ".DS_Store" {
          plan.skipped.append(relative)
          continue
        }
        if let target = symlinks[entry.path] {
          if entry.isDirectory {
            plan.skipped.append(relative)
            continue
          }
          let resolved = resolveSymlink(entryPath: entry.path, target: target)
          guard resolved.isUnder(root), resolved != root else {
            plan.skipped.append(relative)
            continue
          }
          plan.files.append(PlannedFile(relativePath: relative, guestPath: resolved))
          continue
        }
        if entry.isDirectory {
          plan.directories.append(relative)
          queue.append(entry.path)
        } else {
          plan.files.append(PlannedFile(relativePath: relative, guestPath: entry.path))
        }
      }
    }
    plan.files.sort { $0.relativePath < $1.relativePath }
    plan.directories.sort()
    return plan
  }

  /// Copies a planned guest tree into a local folder.
  static func copyGuestToLocal(
    backend: FileBackend,
    server: OpenCodeServer,
    plan: GuestPlan,
    destination: URL,
    fileCapBytes: Int64,
    progress: @escaping @Sendable (Progress) async -> Void
  ) async throws(FileBackendError) -> Outcome {
    let manager = FileManager.default
    do {
      try manager.createDirectory(at: destination, withIntermediateDirectories: true)
      for directory in plan.directories {
        try manager.createDirectory(
          at: destination.appendingPathComponent(directory, isDirectory: true),
          withIntermediateDirectories: true
        )
      }
    } catch {
      throw FileBackendError.server(status: nil, message: error.localizedDescription)
    }
    var done = 0
    var bytes: Int64 = 0
    for file in plan.files {
      if Task.isCancelled { throw FileBackendError.cancelled }
      await progress(Progress(
        doneFiles: done, totalFiles: plan.files.count,
        doneBytes: bytes, totalBytes: 0,
        currentName: file.relativePath
      ))
      let data = try await backend.read(server, file.guestPath, fileCapBytes)
      let target = destination.appendingPathComponent(file.relativePath)
      do {
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
      } catch {
        throw FileBackendError.server(status: nil, message: error.localizedDescription)
      }
      bytes += Int64(data.count)
      done += 1
    }
    return Outcome(files: done, bytes: bytes, skipped: plan.skipped)
  }

  /// Moves a guest path (rename within the guest), honoring
  /// the conflict policy against the destination folder's
  /// listing. Returns the final path.
  static func moveGuest(
    backend: FileBackend,
    server: OpenCodeServer,
    from: GuestPath,
    toFolder: GuestPath,
    policy: ConflictPolicy
  ) async throws(FileBackendError) -> GuestPath {
    guard let initial = toFolder.appending(from.name) else {
      throw FileBackendError.server(status: nil, message: "That path can’t be used.")
    }
    var destination = initial
    if policy == .keepBoth {
      let existing = (try? await backend.list(server, toFolder)) ?? []
      let taken = Set(existing.map(\.name))
      if taken.contains(from.name), let renamed = toFolder.appending(FileEntry.keepBothName(for: from.name, taken: taken)) {
        destination = renamed
      }
    }
    try await backend.rename(server, from, destination)
    return destination
  }

  static func resolveSymlink(entryPath: GuestPath, target: String) -> GuestPath {
    if target.hasPrefix("/") {
      return GuestPath(target) ?? entryPath
    }
    return entryPath.parent.appending(relativePath: target) ?? entryPath
  }
}
