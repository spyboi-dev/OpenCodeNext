import Foundation

/// Shared pieces for Import Project and Export Project: the
/// phone-side Projects folder (Files › On My iPhone › OpenCode ›
/// Projects), the guest Projects folder, and the export
/// timestamps. The copying itself runs on the shared
/// `FileOperations` engine. Copies are manual snapshots —
/// nothing syncs in the background.
nonisolated enum ProjectTransfer {
  static let guestProjectsRoot = "/home/termx/Projects"
  static let sizeWarningBytes: Int64 = 500_000_000
  static let exportFileCapBytes: Int64 = 200_000_000

  static var documentsURL: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
  }

  static var phoneProjectsURL: URL {
    documentsURL.appendingPathComponent("Projects", isDirectory: true)
  }

  static var exportsRecordURL: URL {
    documentsURL
      .appendingPathComponent("Engine", isDirectory: true)
      .appendingPathComponent("project-exports.json")
  }

  static func logImport(_ line: String) {
    OCEngine.shared().appendLogSync("Import project: \(line)")
  }

  static func logExport(_ line: String) {
    OCEngine.shared().appendLogSync("Export project: \(line)")
  }

  /// The record file maps guest paths to epoch seconds; `0`
  /// means the phone folder was created (mirror of a new guest
  /// project) but never exported.
  static func loadRecord() -> [String: Double] {
    guard let data = try? Data(contentsOf: exportsRecordURL),
          let raw = try? JSONDecoder().decode([String: Double].self, from: data) else { return [:] }
    return raw
  }

  /// Export timestamps by guest path (created-but-not-exported
  /// entries excluded).
  static func loadExports() -> [String: Date] {
    loadRecord()
      .filter { $0.value > 0 }
      .mapValues { Date(timeIntervalSince1970: $0) }
  }

  /// Guest paths whose phone folder exists but was never
  /// exported ("Not exported yet").
  static func loadCreatedProjects() -> Set<String> {
    Set(loadRecord().filter { $0.value == 0 }.keys)
  }

  private static func writeRecord(_ raw: [String: Double]) {
    do {
      let data = try JSONEncoder().encode(raw)
      try FileManager.default.createDirectory(
        at: exportsRecordURL.deletingLastPathComponent(),
        withIntermediateDirectories: true
      )
      try data.write(to: exportsRecordURL, options: .atomic)
    } catch {
      AppLog.app.notice("Export record write failed: \(error.localizedDescription)")
    }
  }

  static func recordExport(guestPath: String, at date: Date = Date()) {
    var raw = loadRecord()
    raw[guestPath] = date.timeIntervalSince1970
    writeRecord(raw)
  }

  /// Records a mirror folder created for a new guest project,
  /// until its first export.
  static func recordCreated(guestPath: String) {
    var raw = loadRecord()
    guard raw[guestPath] == nil else { return }
    raw[guestPath] = 0
    writeRecord(raw)
  }

  /// Drops records whose phone folder is gone (deleted in
  /// Files): the guest project stays, its export state clears.
  static func pruneRecord(phoneNames: [String]) {
    let names = Set(phoneNames)
    var raw = loadRecord()
    let before = raw.count
    raw = raw.filter { entry in
      guard entry.key.hasPrefix(guestProjectsRoot + "/") else { return true }
      return names.contains((entry.key as NSString).lastPathComponent)
    }
    if raw.count != before { writeRecord(raw) }
  }

  // MARK: Phone folders (the merged project list)

  static func guestProjectPath(name: String) -> String {
    guestProjectsRoot + "/" + name
  }

  /// Subdirectories of `Documents/Projects`, sorted. Export
  /// temp folders (dot-prefixed) never list.
  static func phoneFolderNames() -> [String] {
    let manager = FileManager.default
    guard let names = try? manager.contentsOfDirectory(atPath: phoneProjectsURL.path) else { return [] }
    return names
      .filter { !$0.hasPrefix(".") }
      .filter { name in
        var isDirectory: ObjCBool = false
        let exists = manager.fileExists(
          atPath: phoneProjectsURL.appendingPathComponent(name).path,
          isDirectory: &isDirectory
        )
        return exists && isDirectory.boolValue
      }
      .sorted()
  }

  /// Rescans the phone Projects folder, prunes stale export
  /// records, and logs the merged counts.
  static func rescanPhoneFolders(guestCount: Int) -> [String] {
    let names = phoneFolderNames()
    pruneRecord(phoneNames: names)
    OCEngine.shared().appendLogSync("Projects: phone folders=\(names.count) guest=\(guestCount)")
    return names
  }

  /// A new guest project under `/home/termx/Projects` gets its
  /// mirror folder in Files immediately (empty; contents move
  /// only on Export). Returns the project name when mirrored.
  @discardableResult
  static func mirrorCreatedProject(guestPath: String) -> String? {
    let prefix = guestProjectsRoot + "/"
    guard guestPath.hasPrefix(prefix) else { return nil }
    let name = String(guestPath.dropFirst(prefix.count))
    guard !name.isEmpty, !name.contains("/") else { return nil }
    do {
      try FileManager.default.createDirectory(
        at: phoneProjectsURL.appendingPathComponent(name, isDirectory: true),
        withIntermediateDirectories: true
      )
    } catch {
      AppLog.app.notice("Project mirror folder create failed: \(error.localizedDescription)")
      return nil
    }
    recordCreated(guestPath: guestPath)
    return name
  }

  /// The first free `name`, `name-2`, `name-3`, … against
  /// the guest Projects listing and the phone Projects folder.
  static func freeName(_ name: String, guestNames: Set<String>) -> String {
    var candidate = name
    var suffix = 2
    while guestNames.contains(candidate)
      || FileManager.default.fileExists(atPath: phoneProjectsURL.appendingPathComponent(candidate).path) {
      candidate = "\(name)-\(suffix)"
      suffix += 1
    }
    return candidate
  }
}
