import ComposableArchitecture
import Foundation
import UIKit

nonisolated extension OpenCodeClient {
  @concurrent
  static func requestMarkdownImage(
    _ server: OpenCodeServer,
    directory: String?,
    source: String,
    fallback: AgentFileReference.Target?
  ) async -> UIImage? {
    @Dependency(\.transcriptImageCache) var cache
    return await requestMarkdownImage(server, directory: directory, source: source, fallback: fallback, cache: cache)
  }

  @concurrent
  static func requestMarkdownImage(
    _ server: OpenCodeServer,
    directory: String?,
    source: String,
    fallback: AgentFileReference.Target?,
    cache: DecodedImageCache
  ) async -> UIImage? {
    let cacheKey = "markdown:\(server.persistenceID)|\(directory ?? "")|\(source)"
    if let cached = cache.image(forKey: cacheKey) { return cached }
    @Dependency(\.serverLink) var link
    let server = link.resolve(server)
    if source.hasPrefix("data:image/"), let comma = source.firstIndex(of: ",") {
      let encoded = source[source.index(after: comma)...]
      guard source[..<comma].contains(";base64"),
            encoded.utf8.count <= (25 * 1024 * 1024 + 2) / 3 * 4,
            let data = Data(base64Encoded: String(encoded)),
            data.count <= 25 * 1024 * 1024,
            // Decoded here, off the main actor, so drawing never decompresses it.
            let image = UIImage(data: data).map({ $0.preparingForDisplay() ?? $0 })
      else { return nil }
      cache.insert(image, forKey: cacheKey)
      return image
    }
    let outside = fallback.flatMap {
      server.fileReadRequest(location: $0.location, relativePath: $0.relativePath)
    }
    guard let request = server.imageRequest(for: source, in: directory) ?? outside,
          let requestURL = request.url
    else { return nil }
    let isExternalURL = URL(string: source).map { ["http", "https"].contains($0.scheme?.lowercased() ?? "") } ?? false
    let isServerRead = !isExternalURL && requestURL.path.hasPrefix("/api/fs/read/") && server.matchesOrigin(of: requestURL)
    let contact = server.persistenceID
    @Dependency(\.openCodeTransport) var transport
    guard let data = try? await NetworkRetry.run(
      idempotency: .idempotent,
      label: isServerRead ? "GET /api/fs/read" : "GET image",
      reachable: isServerRead ? { @Sendable in await ServerContact.shared.next(from: contact) } : nil,
      operation: { _ throws(OpenCodeClientError) in
        let observation = NetworkObservation(
          request: request, diagnosticPath: isServerRead ? "/api/fs/read/<redacted>" : "/external/image",
          sendsCorrelation: isServerRead
        )
        defer { observation.end() }
        do {
          let (data, response) = try await transport.measuredRequest.data(for: observation.request, delegate: observation.delegate)
          observation.received(data, response: response)
          if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw OpenCodeClientError(
              message: "The server returned HTTP \(http.statusCode).",
              statusCode: http.statusCode,
              retryAfter: OpenCodeClientError.retryAfter(http.value(forHTTPHeaderField: "Retry-After"))
            )
          }
          if isServerRead {
            ServerContact.shared.heard(from: contact, at: requestURL)
          }
          return data
        } catch let error as OpenCodeClientError {
          throw error
        } catch {
          observation.failed(error)
          let transport = isServerRead ? TransportFailure(error, requestURL: requestURL, contact: .shared) : TransportFailure(error)
          throw transport.map(OpenCodeClientError.unreachable)
            ?? OpenCodeClientError(message: OpenCodeClientError.unreachableMessage)
        }
      }
    ),
      data.count <= 25 * 1024 * 1024,
      let image = UIImage(data: data).map({ $0.preparingForDisplay() ?? $0 })
    else { return nil }
    cache.insert(image, forKey: cacheKey)
    return image
  }

  // MARK: File uploads

  private struct WrittenFilePayload: Decodable, Sendable { var path: String }

  /// One directory per upload keeps the original name without collisions,
  /// matching desktop's `${tmp}/uploads/${uuid}/${name}`.
  nonisolated static func uploadPath(tmp: String, id: UUID = UUID(), name: String) -> String {
    let base = tmp.hasSuffix("/") ? String(tmp.dropLast()) : tmp
    return "\(base)/uploads/\(id.uuidString.lowercased())/\(AttachmentFileType.sanitizedName(name))"
  }

  static func uploadFile(
    _ server: OpenCodeServer,
    directory: String?,
    file: URL,
    name: String
  ) -> AsyncThrowingStream<OpenCodeUploadEvent, any Error> {
    AsyncThrowingStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
      let task = Task {
        do {
          let path = try await performUpload(server, directory: directory, file: file, name: name) { sent in
            continuation.yield(.progress(sent: sent))
          }
          continuation.yield(.finished(path: path))
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  @concurrent
  private static func performUpload(
    _ server: OpenCodeServer,
    directory: String?,
    file: URL,
    name: String,
    progress: @escaping @Sendable (Int64) -> Void
  ) async throws -> String {
    let info: InfoPayload
    do throws(OpenCodeClientError) {
      info = try await request(path: "/api/info", retry: NetworkRetry.currentPolicy(default: .send), server: server)
    } catch {
      if error.statusCode == 404 { throw OpenCodeClientError.uploadsUnsupported }
      throw error
    }
    // `paths.tmp` arrived just before the write route; without it, uploads have nowhere to go.
    guard let tmp = info.paths?.tmp, !tmp.isEmpty else { throw OpenCodeClientError.uploadsUnsupported }
    let query = locationQuery(directory) + [URLQueryItem(name: "path", value: uploadPath(tmp: tmp, name: name))]
    guard server.endpoint(path: "/api/experimental/fs/write", query: query) != nil else {
      throw OpenCodeClientError(message: "Enter a valid HTTP or HTTPS server URL.")
    }
    // The same path on every attempt: a retry overwrites, never duplicates.
    // Like any request, it goes again as soon as the server answers anything,
    // at whichever address answers then.
    // Something the person is sending: it rides out a long drop like a send.
    let contact = server.persistenceID
    @Dependency(\.serverLink) var link
    do {
      return try await NetworkRetry.run(
        NetworkRetry.currentPolicy(default: .send),
        idempotency: .idempotent,
        label: "POST /api/experimental/fs/write",
        reachable: { await ServerContact.shared.next(from: contact) }
      ) { _ throws(OpenCodeClientError) in
        let target = await link.route(server)
        guard let url = target.endpoint(path: "/api/experimental/fs/write", query: query) else {
          throw OpenCodeClientError(message: "Enter a valid HTTP or HTTPS server URL.")
        }
        let sentAt = ContinuousClock.now
        do throws(OpenCodeClientError) {
          return try await writeUpload(to: url, file: file, server: target, progress: progress)
        } catch {
          if let transport = error.transport {
            if transport == .notSent { link.invalidate(server, target.url) } else { link.requestFailed(server, target.url, sentAt) }
          }
          throw error
        }
      }
    } catch {
      if Task.isCancelled { throw CancellationError() }
      throw error
    }
  }

  @concurrent
  private static func writeUpload(
    to url: URL,
    file: URL,
    server: OpenCodeServer,
    progress: @escaping @Sendable (Int64) -> Void
  ) async throws(OpenCodeClientError) -> String {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    // An idle interval: a stalled body trips it, a slow but moving one doesn't.
    request.timeoutInterval = 120
    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    server.authorize(&request)

    let observation = NetworkObservation(request: request, diagnosticPath: "/api/experimental/fs/write")
    defer { observation.end() }
    @Dependency(\.openCodeTransport) var sessions
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await sessions.request.upload(
        for: observation.request,
        fromFile: file,
        delegate: UploadProgressDelegate(report: progress, metrics: observation.delegate)
      )
      observation.received(data, response: response)
    } catch {
      observation.failed(error)
      let transport = TransportFailure(error)
      if !Task.isCancelled {
        AppLog.network.notice("Upload: \(logDescription(error)) → \(transport?.rawValue ?? "not retryable")")
      }
      // Cancellation carries no transport, so it isn't retried.
      throw transport.map(OpenCodeClientError.unreachable)
        ?? OpenCodeClientError(message: OpenCodeClientError.unreachableMessage)
    }
    guard let status = (response as? HTTPURLResponse)?.statusCode else {
      throw OpenCodeClientError(message: "The server returned an invalid response.")
    }
    // A missing route is a bare 404; a missing location carries a tagged error body.
    if status == 404, !(String(data: data, encoding: .utf8) ?? "").contains("Location") {
      throw OpenCodeClientError.uploadsUnsupported
    }
    guard (200..<300).contains(status) else {
      throw OpenCodeClientError(
        message: status == 401 ? "The server rejected these credentials." : "The server returned HTTP \(status).",
        statusCode: status,
        retryAfter: OpenCodeClientError.retryAfter((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"))
      )
    }
    ServerContact.shared.heard(from: server.persistenceID)
    return try decoded(DataPayload<WrittenFilePayload>.self, from: MeasuredResponse(
      data: data, requestID: observation.id, correlation: observation.correlation
    )).data.path
  }

  private struct DirectoryListingPayload: Decodable, Sendable {
    struct Location: Decodable, Sendable { var directory: String }
    struct Entry: Decodable, Sendable {
      var path: String
      var type: String
      /// Present only when the server sends them; System Files
      /// fills gaps with a stat pass.
      var size: Double?
      var modified: Double?
      var mtime: Double?
      var modifiedAt: String?
    }
    var location: Location
    var data: [Entry]
  }

  @concurrent
  static func requestListDirectory(
    _ server: OpenCodeServer,
    path: String?
  ) async throws(OpenCodeClientError) -> OpenCodeDirectoryListing {
    let payload: DirectoryListingPayload
    do throws(OpenCodeClientError) {
      // No location: the server's default one, already running, resolves
      // absolute paths anywhere on its disk.
      payload = try await request(path: "/api/fs/list", query: path.map { [URLQueryItem(name: "path", value: $0)] } ?? [], server: server)
    } catch var error where error.statusCode.map { $0 != 401 } == true {
      // A missing folder, or a file, answers 500. Only the words change.
      error.message = "The server couldn’t list this folder"
      throw error
    }
    return directoryListing(payload, path: path)
  }

  /// Entry paths are relative to the location, so they resolve against it.
  /// Folders sort by name, hidden ones after the rest.
  nonisolated static func directoryListing(location: String, path: String?, entries: [(path: String, type: String)]) -> OpenCodeDirectoryListing {
    let resolve = { (relative: String) in ServerPath.resolve(relative, against: location) }
    let directory = resolve(path ?? location)
    let folders = entries.filter { $0.type == "directory" }
      .map { resolve($0.path) }
      .filter { $0 != directory }
    let name = ServerPath.name(of:)
    let sorted = Array(Set(folders)).sorted {
      let (a, b) = (name($0), name($1))
      if a.hasPrefix(".") != b.hasPrefix(".") { return !a.hasPrefix(".") }
      return a.localizedStandardCompare(b) == .orderedAscending
    }
    return OpenCodeDirectoryListing(directory: directory, folders: sorted)
  }

  private static func directoryListing(_ payload: DirectoryListingPayload, path: String?) -> OpenCodeDirectoryListing {
    directoryListing(location: payload.location.directory, path: path, entries: payload.data.map { ($0.path, $0.type) })
  }

  // MARK: System Files

  /// Every entry in one directory (`GET /api/fs/list` through the
  /// server's default location, so no new location boots). A
  /// missing folder throws; System Files treats an absent root as
  /// an empty folder.
  @concurrent
  static func requestSystemFilesList(
    _ server: OpenCodeServer,
    path: String
  ) async throws(OpenCodeClientError) -> [SystemFileEntry] {
    let payload: DirectoryListingPayload = try await request(
      path: "/api/fs/list",
      query: [URLQueryItem(name: "path", value: path)],
      server: server
    )
    return systemFileEntries(payload, path: path)
  }

  private nonisolated static func systemFileEntries(_ payload: DirectoryListingPayload, path: String) -> [SystemFileEntry] {
    let location = payload.location.directory
    let directory = ServerPath.resolve(path, against: location)
    return payload.data.compactMap { entry in
      let absolute = ServerPath.resolve(entry.path, against: location)
      guard absolute != directory else { return nil }
      let modified = entry.modified ?? entry.mtime
      return SystemFileEntry(
        path: absolute,
        isDirectory: entry.type == "directory",
        size: entry.size.map { Int64($0) },
        modifiedAt: modified.map { Date(timeIntervalSince1970: $0 > 10_000_000_000 ? $0 / 1_000 : $0) }
          ?? entry.modifiedAt.flatMap { ISO8601DateFormatter().date(from: $0) }
      )
    }
  }

  /// One file's bytes (`GET /api/fs/read`), capped: a file larger
  /// than `maxBytes` throws naming its size. The read is scoped to
  /// the file's own folder, so it boots no other location.
  @concurrent
  static func requestSystemFileRead(
    _ server: OpenCodeServer,
    path: String,
    maxBytes: Int64
  ) async throws(OpenCodeClientError) -> Data {
    guard let parent = ServerPath.parent(of: path) else {
      throw OpenCodeClientError(message: "That path can’t be read.")
    }
    @Dependency(\.serverLink) var link
    @Dependency(\.openCodeTransport) var transport
    let target = await link.route(server)
    guard var request = target.fileReadRequest(location: parent, relativePath: ServerPath.name(of: path)) else {
      throw OpenCodeClientError(message: "Enter a valid HTTP or HTTPS server URL.")
    }
    request.setValue("bytes=0-\(maxBytes)", forHTTPHeaderField: "Range")
    request.timeoutInterval = 60
    let (data, urlResponse) = try await NetworkRetry.run(
      NetworkRetry.currentPolicy,
      idempotency: .idempotent,
      label: "GET /api/fs/read",
      reachable: { await ServerContact.shared.next(from: server.persistenceID) }
    ) { _ throws(OpenCodeClientError) in
      do {
        return try await transport.measuredRequest.data(for: request)
      } catch {
        throw TransportFailure(error).map(OpenCodeClientError.unreachable)
          ?? OpenCodeClientError(message: OpenCodeClientError.unreachableMessage)
      }
    }
    guard let http = urlResponse as? HTTPURLResponse else {
      throw OpenCodeClientError(message: "The server returned an invalid response.")
    }
    guard (200..<300).contains(http.statusCode) else {
      throw OpenCodeClientError(
        message: http.statusCode == 401 ? "The server rejected these credentials." : "The server returned HTTP \(http.statusCode).",
        statusCode: http.statusCode,
        retryAfter: OpenCodeClientError.retryAfter(http.value(forHTTPHeaderField: "Retry-After"))
      )
    }
    ServerContact.shared.heard(from: server.persistenceID)
    let total = contentRangeTotal(http.value(forHTTPHeaderField: "Content-Range"))
      ?? (http.expectedContentLength > 0 ? http.expectedContentLength : nil)
    if let total, total > maxBytes {
      throw OpenCodeClientError(message: "This file is \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file)).")
    }
    guard Int64(data.count) <= maxBytes else {
      throw OpenCodeClientError(message: "This file is larger than \(ByteCountFormatter.string(fromByteCount: maxBytes, countStyle: .file)).")
    }
    return data
  }

  nonisolated static func contentRangeTotal(_ header: String?) -> Int64? {
    guard let header, let slash = header.lastIndex(of: "/") else { return nil }
    return Int64(header[header.index(after: slash)...])
  }

  /// Writes `data` to an absolute path through the same upload
  /// path attachments use (`POST /api/experimental/fs/write`,
  /// parent directories created).
  @concurrent
  static func requestSystemFileWrite(
    _ server: OpenCodeServer,
    path: String,
    data: Data
  ) async throws(OpenCodeClientError) -> Void {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("opencode-system-file-\(UUID().uuidString)")
    do { try data.write(to: scratch, options: .atomic) }
    catch { throw OpenCodeClientError(message: "The file couldn’t be prepared for writing.") }
    defer {
      do { try FileManager.default.removeItem(at: scratch) }
      catch { AppLog.network.notice("System file scratch cleanup failed: \(error.localizedDescription)") }
    }
    do {
      for try await event in uploadSystemFile(server, path: path, file: scratch) {
        if case .finished = event { return }
      }
    } catch let error as OpenCodeClientError {
      throw error
    } catch {
      throw OpenCodeClientError(message: error.localizedDescription)
    }
    throw OpenCodeClientError(message: "The server didn’t confirm the write.")
  }

  /// Streams a local file to an absolute path on the server.
  nonisolated static func uploadSystemFile(
    _ server: OpenCodeServer,
    path: String,
    file: URL
  ) -> AsyncThrowingStream<OpenCodeUploadEvent, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do throws(OpenCodeClientError) {
          let written = try await writeSystemFile(server, path: path, file: file) { sent in
            continuation.yield(.progress(sent: sent))
          }
          continuation.yield(.finished(path: written))
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  @concurrent
  private static func writeSystemFile(
    _ server: OpenCodeServer,
    path: String,
    file: URL,
    progress: @escaping @Sendable (Int64) -> Void
  ) async throws(OpenCodeClientError) -> String {
    @Dependency(\.serverLink) var link
    let target = await link.route(server)
    guard let url = target.endpoint(
      path: "/api/experimental/fs/write",
      query: locationQuery(ServerPath.parent(of: path)) + [URLQueryItem(name: "path", value: path)]
    ) else {
      throw OpenCodeClientError(message: "Enter a valid HTTP or HTTPS server URL.")
    }
    return try await NetworkRetry.run(
      NetworkRetry.currentPolicy,
      idempotency: .unsafe,
      label: "POST /api/experimental/fs/write",
      reachable: { await ServerContact.shared.next(from: server.persistenceID) }
    ) { _ throws(OpenCodeClientError) in
      try await writeUpload(to: url, file: file, server: target, progress: progress)
    }
  }
}
