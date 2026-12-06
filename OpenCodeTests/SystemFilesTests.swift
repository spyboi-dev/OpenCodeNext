import ComposableArchitecture
import Foundation
import Testing

@testable import OpenCode

@MainActor
struct SystemFilesTests {
  private let server = OpenCodeServer(url: "http://localhost:9", username: "", password: "")

  private func entry(_ path: String, kind: FileEntry.Kind = .file, size: Int64? = nil, modified: Date? = nil) -> FileEntry {
    FileEntry(path: GuestPath(path)!, kind: kind, size: size, modifiedAt: modified)
  }

  private func backend(
    list: @escaping @Sendable (OpenCodeServer, GuestPath) async throws(FileBackendError) -> [FileEntry] = { _, _ in [] },
    stat: @escaping @Sendable (OpenCodeServer, [GuestPath]) async -> [GuestPath: FileStat] = { _, _ in [:] },
    read: @escaping @Sendable (OpenCodeServer, GuestPath, Int64) async throws(FileBackendError) -> Data = { _, _, _ in Data() },
    write: @escaping @Sendable (OpenCodeServer, GuestPath, Data) async throws(FileBackendError) -> Void = { _, _, _ in },
    mkdir: @escaping @Sendable (OpenCodeServer, GuestPath) async throws(FileBackendError) -> Void = { _, _ in },
    rename: @escaping @Sendable (OpenCodeServer, GuestPath, GuestPath) async throws(FileBackendError) -> Void = { _, _, _ in },
    delete: @escaping @Sendable (OpenCodeServer, GuestPath) async throws(FileBackendError) -> Void = { _, _ in }
  ) -> FileBackend {
    FileBackend(
      list: list, stat: stat, read: read, write: write,
      upload: { _, _, _ in AsyncThrowingStream { $0.finish() } },
      mkdir: mkdir, rename: rename, delete: delete,
      copy: { _, _, _ in },
      symlinks: { _, _ in [:] },
      fileCount: { _, _ in 0 }
    )
  }

  @Test func landingChainWalksParentsToRoot() {
    let chain = SystemFilesFeature.routeChain(to: SystemFilesFeature.landingPath)
    #expect(chain == [
      .folder(GuestPath("/root")!),
      .folder(GuestPath("/root/.config")!),
      .folder(GuestPath("/root/.config/opencode")!),
    ])
    #expect(SystemFilesFeature.routeChain(to: .root) == [])
    let segments = SystemFilesFeature.segments(of: SystemFilesFeature.landingPath)
    #expect(segments.map(\.title) == ["/", "root", ".config", "opencode"])
  }

  @Test func missingShortcutFolderListsAsEmpty() async {
    let store = TestStore(initialState: SystemFilesFeature.State(server: server)) {
      SystemFilesFeature()
    } withDependencies: {
      $0.fileBackend = backend(list: { (_: OpenCodeServer, _: GuestPath) async throws(FileBackendError) -> [FileEntry] in throw FileBackendError.server(status: 500, message: "The server returned HTTP 500.") })
    }
    let skills = SystemFilesFeature.Shortcut.skills.path
    await store.send(.folderAppeared(skills)) {
      $0.listings[skills] = .loading
    }
    await store.receive(\.listed) {
      $0.listings[skills] = .loaded([])
    }
  }

  @Test func missingSystemFolderFailsWithRetryCopy() async {
    let store = TestStore(initialState: SystemFilesFeature.State(server: server)) {
      SystemFilesFeature()
    } withDependencies: {
      $0.fileBackend = backend(list: { (_: OpenCodeServer, _: GuestPath) async throws(FileBackendError) -> [FileEntry] in throw FileBackendError.server(status: 500, message: "The server returned HTTP 500.") })
    }
    let path = GuestPath("/etc/gone")!
    await store.send(.folderAppeared(path)) {
      $0.listings[path] = .loading
    }
    await store.receive(\.listed) {
      $0.listings[path] = .failed("Couldn’t load files. The server returned HTTP 500.")
    }
  }

  @Test func listingFillsSizesThroughCache() async {
    let file = entry("/root/.config/opencode/opencode.json")
    let store = TestStore(initialState: SystemFilesFeature.State(server: server)) {
      SystemFilesFeature()
    } withDependencies: {
      $0.fileBackend = backend(
        list: { _, _ in [file] },
        stat: { _, paths in
          #expect(paths == [file.path])
          return [file.path: FileStat(size: 42, modifiedAt: Date(timeIntervalSince1970: 1_700_000_000), mode: 0o644, owner: "root")]
        }
      )
    }
    let path = SystemFilesFeature.Shortcut.config.path
    await store.send(.folderAppeared(path)) {
      $0.listings[path] = .loading
    }
    await store.receive(\.listed) {
      $0.listings[path] = .loaded([file])
    }
    await store.receive(\.statsFilled) {
      var filled = file
      filled.size = 42
      filled.modifiedAt = Date(timeIntervalSince1970: 1_700_000_000)
      filled.mode = 0o644
      filled.owner = "root"
      $0.listings[path] = .loaded([filled])
    }
  }

  @Test func textEditSavesThroughBackendAndReloadsFolder() async {
    let file = entry("/root/.config/opencode/skills/demo/SKILL.md", size: 5)
    let parent = GuestPath("/root/.config/opencode/skills/demo")!
    let store = TestStore(initialState: SystemFilesFeature.State(server: server)) {
      SystemFilesFeature()
    } withDependencies: {
      $0.fileBackend = backend(
        list: { _, _ in [file] },
        read: { _, _, _ in Data("hello".utf8) },
        write: { _, path, data in
          #expect(path == file.path)
          #expect(String(data: data, encoding: .utf8) == "hello world")
        }
      )
      $0.haptics = .recording(LockIsolated([]))
    }
    await store.send(.fileAppeared(file)) {
      $0.openFile = SystemFilesFeature.OpenFile(entry: file)
    }
    await store.receive(\.fileLoaded) {
      $0.openFile?.phase = .text
      $0.openFile?.buffer = TextBuffer(path: file.path, text: "hello")
    }
    await store.send(.editTapped) {
      $0.openFile?.isEditing = true
    }
    await store.send(.draftChanged("hello world")) {
      $0.openFile?.buffer?.text = "hello world"
    }
    await store.send(.saveTapped) {
      $0.openFile?.isSaving = true
    }
    await store.receive(\.saved) {
      $0.openFile?.isSaving = false
      $0.openFile?.isEditing = false
      $0.openFile?.buffer = TextBuffer(path: file.path, text: "hello world")
      $0.listings[parent] = .loading
    }
    await store.receive(\.listed) {
      $0.listings[parent] = .loaded([file])
    }
    await store.receive(\.statsFilled)
  }

  @Test func deleteRefusesProtectedFoldersAndDeletesFiles() async {
    let file = entry("/root/.local/share/opencode/old.db", size: 10)
    let parent = GuestPath("/root/.local/share/opencode")!
    let store = TestStore(initialState: SystemFilesFeature.State(server: server)) {
      SystemFilesFeature()
    } withDependencies: {
      $0.fileBackend = backend(
        list: { _, _ in [] },
        delete: { _, path in #expect(path == file.path) }
      )
      $0.haptics = .recording(LockIsolated([]))
    }
    await store.send(.deleteTapped(entry("/etc", kind: .directory))) {
      $0.actionError = "That folder can’t be deleted."
    }
    await store.send(.actionErrorDismissed) {
      $0.actionError = nil
    }
    await store.send(.deleteTapped(file)) {
      $0.deleteTarget = file
    }
    await store.send(.deleteConfirmed) {
      $0.deleteTarget = nil
      $0.isMutating = true
    }
    await store.receive(\.mutationFinished) {
      $0.isMutating = false
      $0.listings[parent] = .loading
    }
    await store.receive(\.listed) {
      $0.listings[parent] = .loaded([])
    }
    await store.receive(\.statsFilled)
  }

  @Test func newFolderMkdirThroughBackend() async {
    let parent = GuestPath("/root/.config/opencode/agents")!
    let store = TestStore(initialState: SystemFilesFeature.State(server: server)) {
      SystemFilesFeature()
    } withDependencies: {
      $0.fileBackend = backend(
        list: { _, _ in [] },
        mkdir: { _, path in #expect(path.rawValue == "/root/.config/opencode/agents/reviewer") }
      )
      $0.haptics = .recording(LockIsolated([]))
    }
    await store.send(.newFolderTapped(parent)) {
      $0.prompt = .newFolder(parent: parent)
    }
    await store.send(.promptSubmitted("reviewer")) {
      $0.prompt = nil
      $0.isMutating = true
    }
    await store.receive(\.mutationFinished) {
      $0.isMutating = false
      $0.listings[parent] = .loading
    }
    await store.receive(\.listed) {
      $0.listings[parent] = .loaded([])
    }
    await store.receive(\.statsFilled)
  }
}
