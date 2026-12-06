import Foundation

/// Layer 2 of the in-app file manager: one filesystem entry.
/// Kind comes from the listing; size, modified time, mode, and
/// owner fill lazily from a stat pass.
nonisolated struct FileEntry: Equatable, Hashable, Identifiable, Sendable {
  nonisolated enum Kind: String, Equatable, Sendable {
    case file, directory, symlink, special
  }

  var path: GuestPath
  var kind: Kind
  var size: Int64?
  var modifiedAt: Date?
  var mode: Int?
  var owner: String?

  var id: GuestPath { path }
  var name: String { path.name }
  var isDirectory: Bool { kind == .directory }

  init(path: GuestPath, kind: Kind, size: Int64? = nil, modifiedAt: Date? = nil, mode: Int? = nil, owner: String? = nil) {
    self.path = path
    self.kind = kind
    self.size = size
    self.modifiedAt = modifiedAt
    self.mode = mode
    self.owner = owner
  }

  /// The row's type label: `MD`, `JSON`, `TXT`, the extension
  /// uppercased, or `File` when there is none.
  var typeLabel: String {
    switch path.pathExtension {
    case "md", "markdown": "MD"
    case "json", "jsonc": "JSON"
    case "txt", "text", "log": "TXT"
    case "": "File"
    case let ext: ext.uppercased()
    }
  }

  /// `MD · 56 KB`; type only until the stat pass lands.
  var subtitle: String {
    if isDirectory { return "Folder" }
    guard let size else { return typeLabel }
    return "\(typeLabel) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))"
  }

  /// Text the editor opens; everything else previews. Binary
  /// database files never open in the editor. The buffer's
  /// binary sniff is the final word at load time.
  var looksLikeText: Bool {
    let ext = path.pathExtension
    if ext.isEmpty { return (size ?? 0) <= 1_000_000 }
    return Self.textExtensions.contains(ext)
  }

  static let textExtensions: Set<String> = [
    "md", "markdown", "json", "jsonc", "txt", "text", "ts", "tsx", "js", "jsx",
    "mjs", "cjs", "py", "sh", "bash", "zsh", "yaml", "yml", "toml", "ini", "cfg",
    "conf", "xml", "html", "css", "swift", "kt", "java", "c", "h", "cpp", "rs",
    "go", "rb", "php", "sql", "csv", "log", "env", "gitignore", "dockerfile",
  ]

  nonisolated enum Sort: String, Equatable, Sendable {
    case name, date
  }

  /// Folders first, then the chosen order; dotfiles after the
  /// rest within each group (config lives in `.config`, so
  /// they always show).
  static func sorted(_ entries: [FileEntry], by sort: Sort) -> [FileEntry] {
    entries.sorted { a, b in
      if a.isDirectory != b.isDirectory { return a.isDirectory }
      let hiddenA = a.name.hasPrefix(".")
      let hiddenB = b.name.hasPrefix(".")
      if hiddenA != hiddenB { return !hiddenA }
      switch sort {
      case .name:
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
      case .date:
        switch (a.modifiedAt, b.modifiedAt) {
        case let (x?, y?): return x == y ? a.name.localizedStandardCompare(b.name) == .orderedAscending : x > y
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
      }
    }
  }

  /// `name (2).ext`, `name (3).ext`, … — the keep-both name
  /// for conflicts, first free against `taken`.
  static func keepBothName(for name: String, taken: Set<String>) -> String {
    guard taken.contains(name) else { return name }
    let ext = (name as NSString).pathExtension
    let stem = ext.isEmpty ? name : String(name.dropLast(ext.count + 1))
    var suffix = 2
    while true {
      let candidate = ext.isEmpty ? "\(stem) (\(suffix))" : "\(stem) (\(suffix)).\(ext)"
      if !taken.contains(candidate) { return candidate }
      suffix += 1
    }
  }
}

/// Stat facts for one entry, from the backend's stat pass.
nonisolated struct FileStat: Equatable, Sendable {
  var size: Int64
  var modifiedAt: Date
  var mode: Int?
  var owner: String?
}
