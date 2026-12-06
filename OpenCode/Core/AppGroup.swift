import Foundation

/// The container the app shares with its extensions. Compiled into the app
/// and the share extension (`OpenCodeWidgets` has no App Group).
nonisolated enum AppGroup {
  static let identifier = "group.ai.opencode.mobilecode"

  static var containerURL: URL? {
    // This build ships without app extensions, so there is no app
    // group: fall back to a folder in the app's own container.
    if let shared = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
      return shared
    }
    let fallback = URL.documentsDirectory.appending(component: "AppGroup")
    do {
      try FileManager.default.createDirectory(at: fallback, withIntermediateDirectories: true)
    } catch {
      // The folder is created again on first write; the path is the same.
      return fallback
    }
    return fallback
  }
}
