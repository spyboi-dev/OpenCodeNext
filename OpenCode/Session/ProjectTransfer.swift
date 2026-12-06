import Foundation

/// Shared pieces for Import Project and Export Project: the
/// guest Projects folder, the size caps, name collisions, and
/// the engine-log lines. The copying itself runs on the shared
/// `FileOperations` engine. Copies are manual — nothing syncs,
/// and no phone-side project copy is kept.
nonisolated enum ProjectTransfer {
  static let guestProjectsRoot = "/home/termx/Projects"
  static let sizeWarningBytes: Int64 = 500_000_000
  static let exportFileCapBytes: Int64 = 200_000_000

  static func logImport(_ line: String) {
    OCEngine.shared().appendLogSync("Import project: \(line)")
  }

  static func logExport(_ line: String) {
    OCEngine.shared().appendLogSync("Export project: \(line)")
  }

  /// The first free `name`, `name-2`, `name-3`, … against the
  /// guest Projects listing.
  static func freeName(_ name: String, guestNames: Set<String>) -> String {
    var candidate = name
    var suffix = 2
    while guestNames.contains(candidate) {
      candidate = "\(name)-\(suffix)"
      suffix += 1
    }
    return candidate
  }
}
