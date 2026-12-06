import ComposableArchitecture
import Foundation

/// Layer 3 of the in-app file manager: the filesystem backend.
/// The only layer that knows routes (`/api/fs/list`,
/// `/api/fs/read`, `/api/experimental/fs/write`) or shell
/// quoting (`POST /api/shell` for stat, mkdir, rename, delete,
/// copy — OpenCode 2.3.0 has no file routes for those). Serve
/// runs as root, so every operation has full read/write.
nonisolated enum FileBackendError: Error, Equatable, Sendable {
  case notFound(String)
  case permission(String)
  case tooLarge(String)
  case server(status: Int?, message: String)
  case cancelled

  var message: String {
    switch self {
    case let .notFound(detail), let .permission(detail), let .tooLarge(detail):
      detail
    case let .server(_, message):
      message
    case .cancelled:
      "The operation was cancelled."
    }
  }

  init(_ error: OpenCodeClientError) {
    let lower = error.message.lowercased()
    if error.statusCode == 404 || lower.contains("no such file") || lower.contains("not found") {
      self = .notFound(error.message)
    } else if error.statusCode == 403 || lower.contains("permission") || lower.contains("denied") || lower.contains("eacces") || lower.contains("not permitted") {
      self = .permission(error.message)
    } else if lower.hasPrefix("this file is") || lower.contains("larger than") {
      self = .tooLarge(error.message)
    } else {
      self = .server(status: error.statusCode, message: error.message)
    }
  }
}

nonisolated struct FileBackend: Sendable {
  var list: @Sendable (_ server: OpenCodeServer, _ directory: GuestPath) async throws(FileBackendError) -> [FileEntry]
  var stat: @Sendable (_ server: OpenCodeServer, _ paths: [GuestPath]) async -> [GuestPath: FileStat]
  var read: @Sendable (_ server: OpenCodeServer, _ path: GuestPath, _ maxBytes: Int64) async throws(FileBackendError) -> Data
  var write: @Sendable (_ server: OpenCodeServer, _ path: GuestPath, _ data: Data) async throws(FileBackendError) -> Void
  var upload: @Sendable (_ server: OpenCodeServer, _ path: GuestPath, _ file: URL) -> AsyncThrowingStream<OpenCodeUploadEvent, any Error>
  var mkdir: @Sendable (_ server: OpenCodeServer, _ path: GuestPath) async throws(FileBackendError) -> Void
  var rename: @Sendable (_ server: OpenCodeServer, _ from: GuestPath, _ to: GuestPath) async throws(FileBackendError) -> Void
  var delete: @Sendable (_ server: OpenCodeServer, _ path: GuestPath) async throws(FileBackendError) -> Void
  var copy: @Sendable (_ server: OpenCodeServer, _ from: GuestPath, _ to: GuestPath) async throws(FileBackendError) -> Void
  /// Symlink targets under a folder (`find -type l`), for the
  /// operations engine's skip rules.
  var symlinks: @Sendable (_ server: OpenCodeServer, _ root: GuestPath) async -> [GuestPath: String]
  /// Recursive guest file count (`find -type f`), for
  /// import/export verification.
  var fileCount: @Sendable (_ server: OpenCodeServer, _ root: GuestPath) async throws(FileBackendError) -> Int
}

extension FileBackend {
  /// Maps any client failure into the backend's typed errors.
  nonisolated static func mapError(_ error: any Error) -> FileBackendError {
    if error is CancellationError { return .cancelled }
    if let clientError = error as? OpenCodeClientError { return FileBackendError(clientError) }
    return .server(status: nil, message: error.localizedDescription)
  }

  /// The live backend over the existing client calls. Shell
  /// commands run in `/home/termx` (serve's own location) and
  /// are built only from `GuestPath` values, single-quoted.
  nonisolated static func live(client: OpenCodeClient) -> FileBackend {
    FileBackend(
      list: { (server: OpenCodeServer, directory: GuestPath) async throws(FileBackendError) -> [FileEntry] in
        do {
          let entries = try await client.systemFilesList(server, directory.rawValue)
          return entries.compactMap { entry in
            guard let path = GuestPath(entry.path) else { return nil }
            return FileEntry(
              path: path,
              kind: entry.isDirectory ? .directory : .file,
              size: entry.size,
              modifiedAt: entry.modifiedAt
            )
          }
        } catch {
          throw FileBackend.mapError(error)
        }
      },
      stat: { server, paths in
        guard !paths.isEmpty else { return [:] }
        let command = "stat -c '%s\\t%Y\\t%a\\t%U\\t%n' -- " + paths.map { shellQuoted($0.rawValue) }.joined(separator: " ")
        guard let result = try? await client.runShellCommand(server, GuestPath.home.rawValue, command),
              result.exitCode == 0 else { return [:] }
        var stats: [GuestPath: FileStat] = [:]
        for line in result.output.split(separator: "\n") {
          let parts = line.split(separator: "\t", maxSplits: 4)
          guard parts.count == 5,
                let size = Int64(parts[0]),
                let mtime = Double(parts[1]),
                let path = GuestPath(String(parts[4])) else { continue }
          stats[path] = FileStat(
            size: size,
            modifiedAt: Date(timeIntervalSince1970: mtime),
            mode: Int(parts[2], radix: 8),
            owner: String(parts[3])
          )
        }
        return stats
      },
      read: { (server: OpenCodeServer, path: GuestPath, maxBytes: Int64) async throws(FileBackendError) -> Data in
        do {
          return try await client.systemFileRead(server, path.rawValue, maxBytes)
        } catch {
          throw FileBackend.mapError(error)
        }
      },
      write: { (server: OpenCodeServer, path: GuestPath, data: Data) async throws(FileBackendError) -> Void in
        do {
          try await client.systemFileWrite(server, path.rawValue, data)
        } catch {
          throw FileBackend.mapError(error)
        }
      },
      upload: { server, path, file in
        client.systemFileUpload(server, path.rawValue, file)
      },
      mkdir: { (server: OpenCodeServer, path: GuestPath) async throws(FileBackendError) -> Void in
        _ = try await runChecked(client: client, server: server, command: "mkdir -p -- \(shellQuoted(path.rawValue))")
      },
      rename: { (server: OpenCodeServer, from: GuestPath, to: GuestPath) async throws(FileBackendError) -> Void in
        guard !from.isProtectedTopLevel else {
          throw FileBackendError.permission("That folder can’t be renamed.")
        }
        _ = try await runChecked(client: client, server: server, command: "mv -- \(shellQuoted(from.rawValue)) \(shellQuoted(to.rawValue))")
      },
      delete: { (server: OpenCodeServer, path: GuestPath) async throws(FileBackendError) -> Void in
        guard !path.isProtectedTopLevel else {
          throw FileBackendError.permission("That folder can’t be deleted.")
        }
        _ = try await runChecked(client: client, server: server, command: "rm -rf -- \(shellQuoted(path.rawValue))")
      },
      copy: { (server: OpenCodeServer, from: GuestPath, to: GuestPath) async throws(FileBackendError) -> Void in
        _ = try await runChecked(client: client, server: server, command: "cp -a -- \(shellQuoted(from.rawValue)) \(shellQuoted(to.rawValue))")
      },
      symlinks: { server, root in
        let command = "find \(shellQuoted(root.rawValue)) -type l -printf '%p\\t%l\\n'"
        guard let result = try? await client.runShellCommand(server, GuestPath.home.rawValue, command),
              result.exitCode == 0 else { return [:] }
        var targets: [GuestPath: String] = [:]
        for line in result.output.split(separator: "\n") {
          let parts = line.split(separator: "\t", maxSplits: 1)
          guard parts.count == 2, let path = GuestPath(String(parts[0])) else { continue }
          targets[path] = String(parts[1])
        }
        return targets
      },
      fileCount: { (server: OpenCodeServer, root: GuestPath) async throws(FileBackendError) -> Int in
        let result = try await runChecked(client: client, server: server, command: "find \(shellQuoted(root.rawValue)) -type f | wc -l")
        return Int(result.output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
      }
    )
  }

  /// One shell word: single-quoted, embedded quotes escaped
  /// the POSIX way.
  nonisolated static func shellQuoted(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private nonisolated static func runChecked(
    client: OpenCodeClient,
    server: OpenCodeServer,
    command: String
  ) async throws(FileBackendError) -> ShellCommandResult {
    let result: ShellCommandResult
    do {
      result = try await client.runShellCommand(server, GuestPath.home.rawValue, command)
    } catch {
      throw FileBackend.mapError(error)
    }
    guard result.exitCode == 0 else {
      let detail = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
      let message = detail.isEmpty ? "The command failed (exit \(result.exitCode))." : String(detail.prefix(200))
      throw FileBackendError(OpenCodeClientError(message: message))
    }
    return result
  }
}

nonisolated extension FileBackend: DependencyKey {
  static var liveValue: FileBackend {
    @Dependency(\.openCodeClient) var client
    return .live(client: client)
  }

  static var testValue: FileBackend {
    FileBackend(
      list: { _, _ in [] },
      stat: { _, _ in [:] },
      read: { (_: OpenCodeServer, _: GuestPath, _: Int64) async throws(FileBackendError) -> Data in throw FileBackendError.server(status: nil, message: "Unimplemented") },
      write: { (_: OpenCodeServer, _: GuestPath, _: Data) async throws(FileBackendError) -> Void in throw FileBackendError.server(status: nil, message: "Unimplemented") },
      upload: { _, _, _ in AsyncThrowingStream { $0.finish(throwing: FileBackendError.server(status: nil, message: "Unimplemented")) } },
      mkdir: { (_: OpenCodeServer, _: GuestPath) async throws(FileBackendError) -> Void in throw FileBackendError.server(status: nil, message: "Unimplemented") },
      rename: { (_: OpenCodeServer, _: GuestPath, _: GuestPath) async throws(FileBackendError) -> Void in throw FileBackendError.server(status: nil, message: "Unimplemented") },
      delete: { (_: OpenCodeServer, _: GuestPath) async throws(FileBackendError) -> Void in throw FileBackendError.server(status: nil, message: "Unimplemented") },
      copy: { (_: OpenCodeServer, _: GuestPath, _: GuestPath) async throws(FileBackendError) -> Void in throw FileBackendError.server(status: nil, message: "Unimplemented") },
      symlinks: { _, _ in [:] },
      fileCount: { _, _ in 0 }
    )
  }
}

nonisolated extension DependencyValues {
  var fileBackend: FileBackend {
    get { self[FileBackend.self] }
    set { self[FileBackend.self] = newValue }
  }
}
