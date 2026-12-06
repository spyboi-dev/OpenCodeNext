import Foundation

nonisolated extension OpenCodeClient {
  @concurrent
  static func requestRunningShells(
    _ server: OpenCodeServer,
    directory: String
  ) async throws(OpenCodeClientError) -> [OpenCodeShell] {
    let payload: DataPayload<[ShellInfo]> = try await request(
      path: "/api/shell",
      query: locationQuery(directory),
      server: server
    )
    return payload.data.filter { $0.status == "running" }.map { $0.shell(isListed: true) }
  }

  @concurrent
  static func requestShell(
    _ server: OpenCodeServer,
    directory: String,
    shellID: String
  ) async throws(OpenCodeClientError) -> OpenCodeShell {
    let payload: DataPayload<ShellInfo> = try await request(
      path: "/api/shell/\(shellID)",
      query: locationQuery(directory),
      server: server
    )
    return payload.data.shell(isListed: true)
  }

  @concurrent
  static func requestShellOutput(
    _ server: OpenCodeServer,
    directory: String,
    shellID: String,
    cursor: Int,
    limit: Int
  ) async throws(OpenCodeClientError) -> OpenCodeShellOutputPage {
    let payload: DataPayload<OpenCodeShellOutputPage> = try await request(
      path: "/api/shell/\(shellID)/output",
      query: locationQuery(directory) + [
        URLQueryItem(name: "cursor", value: String(cursor)),
        URLQueryItem(name: "limit", value: String(limit)),
      ],
      timeout: 20,
      server: server
    )
    return payload.data
  }

  /// Running jobs owned by the session or any session below it.
  @concurrent
  static func requestRunningJobs(
    _ server: OpenCodeServer,
    sessionID: String
  ) async throws(OpenCodeClientError) -> [OpenCodeJob] {
    let payload: DataPayload<[JobInfo]> = try await request(
      path: "/api/experimental/job",
      query: [
        URLQueryItem(name: "sessionID", value: sessionID),
        URLQueryItem(name: "descendants", value: "true"),
        URLQueryItem(name: "status", value: "running"),
      ],
      server: server
    )
    return payload.data.map(\.job).filter(\.isRunning)
  }

  @concurrent
  static func requestCancelJob(
    _ server: OpenCodeServer,
    jobID: String
  ) async throws(OpenCodeClientError) {
    _ = try await perform(path: "/api/experimental/job/\(jobID)/cancel", method: "POST", idempotency: .idempotent, server: server)
  }

  @concurrent
  static func requestStopShell(
    _ server: OpenCodeServer,
    directory: String,
    shellID: String
  ) async throws(OpenCodeClientError) {
    _ = try await perform(
      path: "/api/shell/\(shellID)",
      query: locationQuery(directory),
      method: "DELETE",
      server: server
    )
  }

  /// Runs one non-interactive command (`POST /api/shell`) in
  /// `directory` and waits for it to exit, returning its exit
  /// code and combined output. System Files and project import
  /// use it for the mutations the file routes cannot do (mkdir,
  /// rename, delete); callers build commands only from validated
  /// paths. The shell is removed afterwards so no output is
  /// retained.
  @concurrent
  static func requestShellCommand(
    _ server: OpenCodeServer,
    directory: String,
    command: String
  ) async throws(OpenCodeClientError) -> ShellCommandResult {
    struct CreateBody: Encodable, Sendable {
      var command: String
      var cwd: String
    }
    let body: Data
    do { body = try JSONEncoder().encode(CreateBody(command: command, cwd: directory)) }
    catch { throw OpenCodeClientError(message: "The command couldn’t be prepared.") }
    let created: DataPayload<ShellInfo> = try await request(
      path: "/api/shell",
      query: locationQuery(directory),
      method: "POST",
      body: body,
      timeout: 20,
      server: server
    )
    let shellID = created.data.id
    var shell = created.data.shell(isListed: true)
    let deadline = ContinuousClock.now + .seconds(40)
    while shell.status == .running, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(300))
      shell = try await requestShell(server, directory: directory, shellID: shellID)
    }
    var output = ""
    var cursor = 0
    while true {
      let page = try await requestShellOutput(server, directory: directory, shellID: shellID, cursor: cursor, limit: 65_536)
      output += page.output
      if page.cursor <= cursor || page.cursor >= page.size { break }
      cursor = page.cursor
    }
    _ = try? await requestStopShell(server, directory: directory, shellID: shellID)
    guard shell.status != .running else {
      throw OpenCodeClientError(message: "The command didn’t finish in time.")
    }
    return ShellCommandResult(exitCode: shell.exitCode ?? -1, output: output)
  }
}
