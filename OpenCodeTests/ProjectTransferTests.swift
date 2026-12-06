import ComposableArchitecture
import Foundation
import Testing

@testable import OpenCode

@MainActor
struct ProjectTransferTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")

  private func makeSourceFolder() throws -> URL {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("import-source-\(UUID().uuidString)", isDirectory: true)
      .appendingPathComponent("demo", isDirectory: true)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("src", isDirectory: true), withIntermediateDirectories: true)
    try Data("hello".utf8).write(to: root.appendingPathComponent("src/main.txt"))
    try Data("# demo".utf8).write(to: root.appendingPathComponent("README.md"))
    return root
  }

  private func importBackend(guestNames: [String] = []) -> FileBackend {
    FileBackend(
      list: { _, _ in
        guestNames.map { FileEntry(path: GuestPath("/home/termx/Projects/\($0)")!, kind: .directory) }
      },
      stat: { _, _ in [:] },
      read: { _, _, _ in Data() },
      write: { _, _, _ in },
      upload: { _, path, _ in
        AsyncThrowingStream { continuation in
          continuation.yield(.finished(path: path.rawValue))
          continuation.finish()
        }
      },
      mkdir: { _, _ in },
      rename: { _, _, _ in },
      delete: { _, _ in },
      copy: { _, _, _ in },
      symlinks: { _, _ in [:] },
      fileCount: { _, _ in 2 }
    )
  }

  @Test func importCopiesStraightToGuestAndOpensProject() async throws {
    let source = try makeSourceFolder()
    defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }

    let store = TestStore(initialState: ImportProjectFeature.State(server: server)) {
      ImportProjectFeature()
    } withDependencies: {
      $0.fileBackend = importBackend()
      $0.haptics = .recording(LockIsolated([]))
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.picked(source))
    await store.receive(\.scanned)
    // One stage: straight into the guest.
    #expect(store.state.phase == .copyingGuest)
    await store.receive(\.guestCopyFinished)
    await store.receive(\.verified)
    #expect(store.state.phase == .done)
    #expect(store.state.guestPath == "/home/termx/Projects/demo")
    await store.send(.openTapped)
    await store.receive(\.delegate.imported)
  }

  @Test func importCollisionOffersReplaceOrKeepBoth() async throws {
    let source = try makeSourceFolder()
    defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }

    let store = TestStore(initialState: ImportProjectFeature.State(server: server)) {
      ImportProjectFeature()
    } withDependencies: {
      $0.fileBackend = importBackend(guestNames: ["demo"])
      $0.haptics = .recording(LockIsolated([]))
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.picked(source))
    await store.receive(\.scanned)
    #expect(store.state.phase == .collision)
    await store.send(.collisionChosen(replace: false))
    #expect(store.state.targetName == "demo-2")
    #expect(store.state.phase == .copyingGuest)
    await store.send(.cancelTapped)
    #expect(store.state.phase == .cancelled)
  }

  @Test func exportStagesVerifiesAndPresentsShare() async throws {
    let project = OpenCodeProject(id: "p1", name: "demo", directory: "/home/termx/Projects/demo")

    func file(_ path: String, kind: FileEntry.Kind = .file) -> FileEntry {
      FileEntry(path: GuestPath(path)!, kind: kind)
    }
    let backend = FileBackend(
      list: { _, path in
        path.rawValue == "/home/termx/Projects/demo"
          ? [file("/home/termx/Projects/demo/src", kind: .directory), file("/home/termx/Projects/demo/README.md")]
          : [file("/home/termx/Projects/demo/src/main.txt")]
      },
      stat: { _, _ in [:] },
      read: { _, path, _ in Data(path.rawValue.hasSuffix("README.md") ? "# demo".utf8 : "hello".utf8) },
      write: { _, _, _ in },
      upload: { _, _, _ in AsyncThrowingStream { $0.finish() } },
      mkdir: { _, _ in },
      rename: { _, _, _ in },
      delete: { _, _ in },
      copy: { _, _, _ in },
      symlinks: { _, _ in [:] },
      fileCount: { _, _ in 2 }
    )

    let store = TestStore(initialState: ExportProjectFeature.State(server: server, project: project)) {
      ExportProjectFeature()
    } withDependencies: {
      $0.fileBackend = backend
      $0.haptics = .recording(LockIsolated([]))
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.task)
    await store.receive(\.listed)
    await store.receive(\.copied)
    await store.receive(\.verified)
    #expect(store.state.phase == .done)
    // The share sheet presents for the staged folder.
    #expect(store.state.sharePresented)
    let staging = try #require(store.state.stagingURL)
    #expect(FileManager.default.fileExists(atPath: staging.appendingPathComponent("src/main.txt").path))
    #expect(FileManager.default.fileExists(atPath: staging.appendingPathComponent("README.md").path))
    // Dismissing cleans the staging folder.
    await store.send(.dismissTapped)
    await store.receive(\.delegate.dismissed)
    #expect(!FileManager.default.fileExists(atPath: staging.path))
  }
}
