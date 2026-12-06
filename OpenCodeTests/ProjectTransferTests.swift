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

  private func importBackend() -> FileBackend {
    FileBackend(
      list: { _, _ in [] },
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

  @Test func importCopiesPhoneThenGuestAndOpensProject() async throws {
    let source = try makeSourceFolder()
    defer { try? FileManager.default.removeItem(at: source.deletingLastPathComponent()) }
    let phoneCopy = ProjectTransfer.phoneProjectsURL.appendingPathComponent("demo", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: phoneCopy) }

    let store = TestStore(initialState: ImportProjectFeature.State(server: server)) {
      ImportProjectFeature()
    } withDependencies: {
      $0.fileBackend = importBackend()
      $0.haptics = .recording(LockIsolated([]))
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.picked(source))
    await store.receive(\.scanned)
    #expect(store.state.phase == .copyingPhone)
    await store.receive(\.phoneCopyFinished)
    #expect(store.state.phoneCopyReady)
    #expect(FileManager.default.fileExists(atPath: phoneCopy.appendingPathComponent("src/main.txt").path))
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
    let existing = ProjectTransfer.phoneProjectsURL.appendingPathComponent("demo", isDirectory: true)
    try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: existing) }

    let store = TestStore(initialState: ImportProjectFeature.State(server: server)) {
      ImportProjectFeature()
    } withDependencies: {
      $0.fileBackend = importBackend()
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.picked(source))
    await store.receive(\.scanned)
    #expect(store.state.phase == .collision)
    await store.send(.collisionChosen(replace: false))
    #expect(store.state.targetName == "demo-2")
    #expect(store.state.phase == .copyingPhone)
    await store.send(.cancelTapped)
    #expect(store.state.phase == .cancelled)
  }

  @Test func phoneFolderImportWritesGuestOnlyAndKeepsPhoneCopy() async throws {
    // A folder the user added in Files › OpenCode › Projects.
    let phoneCopy = ProjectTransfer.phoneProjectsURL.appendingPathComponent("demo", isDirectory: true)
    try FileManager.default.createDirectory(at: phoneCopy.appendingPathComponent("src", isDirectory: true), withIntermediateDirectories: true)
    try Data("hello".utf8).write(to: phoneCopy.appendingPathComponent("src/main.txt"))
    try Data("# demo".utf8).write(to: phoneCopy.appendingPathComponent("README.md"))
    defer { try? FileManager.default.removeItem(at: phoneCopy) }

    let store = TestStore(initialState: ImportProjectFeature.State(server: server)) {
      ImportProjectFeature()
    } withDependencies: {
      $0.fileBackend = importBackend()
      $0.haptics = .recording(LockIsolated([]))
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.picked(phoneCopy))
    #expect(store.state.sourceIsPhoneCopy)
    await store.receive(\.scanned)
    // No phone-copy stage: straight to the guest copy.
    #expect(store.state.phase == .copyingGuest)
    await store.receive(\.guestCopyFinished)
    await store.receive(\.verified)
    #expect(store.state.phase == .done)
    #expect(store.state.guestPath == "/home/termx/Projects/demo")
    // The phone folder is untouched.
    #expect(FileManager.default.fileExists(atPath: phoneCopy.appendingPathComponent("src/main.txt").path))
  }

  @Test func rescanListsPhoneFoldersPrunesStaleRecordsAndMirrorsNewProjects() throws {
    let manager = FileManager.default
    let phoneCopy = ProjectTransfer.phoneProjectsURL.appendingPathComponent("demo", isDirectory: true)
    try manager.createDirectory(at: phoneCopy, withIntermediateDirectories: true)
    defer { try? manager.removeItem(at: phoneCopy) }
    ProjectTransfer.recordExport(guestPath: "/home/termx/Projects/demo", at: Date(timeIntervalSince1970: 1_700_000_000))
    ProjectTransfer.recordExport(guestPath: "/home/termx/Projects/gone", at: Date(timeIntervalSince1970: 1_700_000_000))

    let names = ProjectTransfer.rescanPhoneFolders(guestCount: 1)
    #expect(names.contains("demo"))
    #expect(ProjectTransfer.loadExports()["/home/termx/Projects/demo"] == Date(timeIntervalSince1970: 1_700_000_000))
    // The deleted phone folder's record is pruned.
    #expect(ProjectTransfer.loadExports()["/home/termx/Projects/gone"] == nil)

    // A new guest project mirrors into Files as created.
    let mirrored = ProjectTransfer.mirrorCreatedProject(guestPath: "/home/termx/Projects/fresh")
    #expect(mirrored == "fresh")
    let fresh = ProjectTransfer.phoneProjectsURL.appendingPathComponent("fresh", isDirectory: true)
    defer { try? manager.removeItem(at: fresh) }
    #expect(manager.fileExists(atPath: fresh.path))
    #expect(ProjectTransfer.loadCreatedProjects().contains("/home/termx/Projects/fresh"))
    #expect(ProjectTransfer.loadExports()["/home/termx/Projects/fresh"] == nil)
    // Outside the Projects root: no mirror.
    #expect(ProjectTransfer.mirrorCreatedProject(guestPath: "/home/termx/other") == nil)
  }

  @Test func exportConfirmsReplaceThenSwapsAndRecordsTime() async throws {
    let project = OpenCodeProject(id: "p1", name: "demo", directory: "/home/termx/Projects/demo")
    let phoneCopy = ProjectTransfer.phoneProjectsURL.appendingPathComponent("demo", isDirectory: true)
    try FileManager.default.createDirectory(at: phoneCopy, withIntermediateDirectories: true)
    try Data("old".utf8).write(to: phoneCopy.appendingPathComponent("stale.txt"))
    defer { try? FileManager.default.removeItem(at: phoneCopy) }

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
      $0.date.now = Date(timeIntervalSince1970: 1_700_000_000)
    }
    store.exhaustivity = .off(showSkippedAssertions: false)

    await store.send(.task)
    #expect(store.state.phase == .confirmReplace)
    await store.send(.replaceConfirmed)
    await store.receive(\.listed)
    await store.receive(\.copied)
    await store.receive(\.verified)
    #expect(store.state.phase == .done)
    #expect(store.state.exportedAt == Date(timeIntervalSince1970: 1_700_000_000))
    #expect(FileManager.default.fileExists(atPath: phoneCopy.appendingPathComponent("src/main.txt").path))
    #expect(!FileManager.default.fileExists(atPath: phoneCopy.appendingPathComponent("stale.txt").path))
    #expect(ProjectTransfer.loadExports()["/home/termx/Projects/demo"] == Date(timeIntervalSince1970: 1_700_000_000))
    await store.receive(\.delegate.exported)
  }
}
