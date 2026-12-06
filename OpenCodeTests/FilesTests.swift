import Foundation
import Testing

@testable import OpenCode

struct FilesTests {
  // MARK: GuestPath

  @Test func normalizeCollapsesDotDotAndSlashes() {
    #expect(GuestPath("/home//termx/./Projects/../Projects/demo")?.rawValue == "/home/termx/Projects/demo")
    #expect(GuestPath("/../../etc")?.rawValue == "/etc")
    #expect(GuestPath("/")?.isRoot == true)
    #expect(GuestPath("relative/path") == nil)
    #expect(GuestPath("") == nil)
  }

  @Test func parentNameExtensionDepth() {
    let path = GuestPath("/root/.config/opencode/SKILL.md")!
    #expect(path.parent.rawValue == "/root/.config/opencode")
    #expect(path.name == "SKILL.md")
    #expect(path.pathExtension == "md")
    #expect(path.depth == 4)
    #expect(GuestPath("/etc/hostname")!.pathExtension == "")
    #expect(GuestPath("/home/termx/.config")!.pathExtension == "")
    #expect(GuestPath.root.parent == .root)
    #expect(GuestPath.root.name == "/")
  }

  @Test func appendingValidatesAndRefusesEscape() {
    let home = GuestPath.home
    #expect(home.appending("Projects")?.rawValue == "/home/termx/Projects")
    #expect(home.appending("a/b") == nil)
    #expect(home.appending("..") == nil)
    #expect(home.appending(relativePath: "Projects/demo")?.rawValue == "/home/termx/Projects/demo")
    #expect(home.appending(relativePath: "../etc/passwd") == nil)
    #expect(home.appending(relativePath: "Projects/../../etc") == nil)
    #expect(GuestPath.root.appending("etc")?.rawValue == "/etc")
  }

  @Test func ancestryAndRelative() {
    let config = GuestPath("/root/.config/opencode")!
    let skills = GuestPath("/root/.config/opencode/skills")!
    #expect(config.isAncestor(of: skills))
    #expect(skills.isUnder(config))
    #expect(skills.relative(to: config) == "skills")
    #expect(config.relative(to: config) == "")
    #expect(GuestPath("/etc/hostname")!.relative(to: config) == nil)
    #expect(GuestPath.root.isAncestor(of: skills))
    #expect(skills.isUnderHome == false)
    #expect(GuestPath("/home/termx/Projects")!.isUnderHome)
  }

  @Test func protectedTopLevelFolders() {
    for raw in ["/", "/etc", "/usr", "/bin", "/sbin", "/lib", "/home", "/root", "/proc", "/sys", "/dev"] {
      #expect(GuestPath(raw)!.isProtectedTopLevel, "\(raw) should be protected")
    }
    #expect(!GuestPath("/etc/hostname")!.isProtectedTopLevel)
    #expect(!GuestPath("/home/termx")!.isProtectedTopLevel)
    #expect(!GuestPath("/root/.config")!.isProtectedTopLevel)
  }

  // MARK: FileEntry

  private func entry(_ path: String, kind: FileEntry.Kind = .file, size: Int64? = nil, modified: Date? = nil) -> FileEntry {
    FileEntry(path: GuestPath(path)!, kind: kind, size: size, modifiedAt: modified)
  }

  @Test func typeLabelsAndSubtitles() {
    #expect(entry("/root/SKILL.md").typeLabel == "MD")
    #expect(entry("/root/opencode.json").typeLabel == "JSON")
    #expect(entry("/root/notes.txt").typeLabel == "TXT")
    #expect(entry("/root/main.ts").typeLabel == "TS")
    #expect(entry("/root/Makefile").typeLabel == "File")
    #expect(entry("/root/SKILL.md", size: 56_000).subtitle == "MD · 56 KB")
    #expect(entry("/root/SKILL.md").subtitle == "MD")
    #expect(entry("/root/skills", kind: .directory).subtitle == "Folder")
  }

  @Test func foldersSortFirstThenNameWithDotfilesLast() {
    let entries = [
      entry("/home/termx/b.txt"),
      entry("/home/termx/zeta", kind: .directory),
      entry("/home/termx/a.txt"),
      entry("/home/termx/alpha", kind: .directory),
      entry("/home/termx/.config", kind: .directory),
      entry("/home/termx/.hidden.txt"),
    ]
    #expect(FileEntry.sorted(entries, by: .name).map(\.name) == ["alpha", "zeta", ".config", "a.txt", "b.txt", ".hidden.txt"])
  }

  @Test func dateSortPutsNewestFirstAndUndatedLast() {
    let entries = [
      entry("/home/termx/undated.txt"),
      entry("/home/termx/old.txt", modified: Date(timeIntervalSince1970: 1_000)),
      entry("/home/termx/new.txt", modified: Date(timeIntervalSince1970: 2_000)),
    ]
    #expect(FileEntry.sorted(entries, by: .date).map(\.name) == ["new.txt", "old.txt", "undated.txt"])
  }

  @Test func keepBothNaming() {
    #expect(FileEntry.keepBothName(for: "demo", taken: []) == "demo")
    #expect(FileEntry.keepBothName(for: "demo", taken: ["demo"]) == "demo (2)")
    #expect(FileEntry.keepBothName(for: "notes.txt", taken: ["notes.txt", "notes (2).txt"]) == "notes (3).txt")
  }

  @Test func textClassificationKeepsDatabasesOut() {
    #expect(entry("/root/SKILL.md").looksLikeText)
    #expect(entry("/root/opencode.json").looksLikeText)
    #expect(entry("/root/Makefile", size: 100).looksLikeText)
    #expect(!entry("/root/opencode.db").looksLikeText)
    #expect(!entry("/root/photo.png").looksLikeText)
  }

  // MARK: TextBuffer

  @Test func binarySniffFindsNUL() {
    #expect(TextBuffer.isBinary(Data([0x41, 0x00, 0x42])))
    #expect(!TextBuffer.isBinary(Data("plain text".utf8)))
    #expect(!TextBuffer.isBinary(Data()))
  }

  @Test func bufferDirtyFindAndPosition() {
    var buffer = TextBuffer(path: GuestPath("/root/notes.txt")!, text: "one\ntwo one\nthree")
    #expect(!buffer.isDirty)
    buffer.text = "one\ntwo one\nthree!"
    #expect(buffer.isDirty)
    buffer.setFindQuery("one")
    #expect(buffer.findMatches.count == 2)
    #expect(buffer.currentMatchPosition?.line == 1)
    #expect(buffer.currentMatchPosition?.column == 1)
    buffer.findNext()
    #expect(buffer.currentMatchPosition?.line == 2)
    #expect(buffer.currentMatchPosition?.column == 5)
    buffer.findNext()
    #expect(buffer.currentMatch == 0)
    buffer.findPrevious()
    #expect(buffer.currentMatch == 1)
    #expect(buffer.lineCount == 3)
    #expect(buffer.lineAndColumn(atOffset: 4).line == 2)
  }

  // MARK: Backend error mapping

  @Test func backendErrorMapping() {
    #expect(FileBackendError(OpenCodeClientError(message: "gone", statusCode: 404)) == .notFound("gone"))
    #expect(FileBackendError(OpenCodeClientError(message: "no", statusCode: 403)) == .permission("no"))
    #expect(FileBackendError(OpenCodeClientError(message: "Permission denied")) == .permission("Permission denied"))
    #expect(FileBackendError(OpenCodeClientError(message: "This file is 30 MB.")) == .tooLarge("This file is 30 MB."))
    #expect(FileBackendError(OpenCodeClientError(message: "boom", statusCode: 500)) == .server(status: 500, message: "boom"))
  }

  @Test func shellQuotingEscapesQuotes() {
    #expect(FileBackend.shellQuoted("/etc/hostname") == "'/etc/hostname'")
    #expect(FileBackend.shellQuoted("/home/termx/it's") == "'/home/termx/it'\\''s'")
    #expect(FileBackend.shellQuoted("/tmp/$(rm -rf)") == "'/tmp/$(rm -rf)'")
  }

  // MARK: Operations scan

  @Test func localScanSkipsDSStoreAndSymlinks() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("files-scan-\(UUID().uuidString)", isDirectory: true)
    let manager = FileManager.default
    try manager.createDirectory(at: root.appendingPathComponent("empty", isDirectory: true), withIntermediateDirectories: true)
    try manager.createDirectory(at: root.appendingPathComponent("src", isDirectory: true), withIntermediateDirectories: true)
    try Data("code".utf8).write(to: root.appendingPathComponent("src/main.txt"))
    try Data("junk".utf8).write(to: root.appendingPathComponent(".DS_Store"))
    try manager.createSymbolicLink(
      at: root.appendingPathComponent("link.txt"),
      withDestinationURL: root.appendingPathComponent("src/main.txt")
    )
    defer { try? manager.removeItem(at: root) }

    let scan = try FileOperations.scanLocal(folder: root)
    #expect(scan.files.map(\.relativePath) == ["src/main.txt"])
    #expect(scan.directories.contains("empty"))
    #expect(scan.skipped.map(\.path).sorted() == [".DS_Store", "link.txt"])
    #expect(scan.totalBytes == 4)
  }
}
