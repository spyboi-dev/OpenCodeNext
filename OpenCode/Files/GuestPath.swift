import Foundation

/// Layer 1 of the in-app file manager: normalized absolute
/// POSIX paths in the guest. Pure and testable — every guard
/// (traversal, protected system folders) is expressed here
/// once, and every other layer speaks `GuestPath`.
nonisolated struct GuestPath: Equatable, Hashable, Sendable, CustomStringConvertible {
  /// The normalized absolute path: `/` or `/a/b` with no
  /// trailing slash, no `.` or `..` components, no `//`.
  let rawValue: String

  static let root = GuestPath(normalized: "/")
  static let home = GuestPath(normalized: "/home/termx")
  static let rootHome = GuestPath(normalized: "/root")

  private init(normalized: String) {
    rawValue = normalized
  }

  /// Parses an absolute path, collapsing `//`, `.`, and `..`.
  /// `..` at the root stays at the root. Nil for relative
  /// paths and empty input.
  init?(_ path: String) {
    guard path.hasPrefix("/") else { return nil }
    rawValue = Self.normalize(path)
  }

  var description: String { rawValue }

  var isRoot: Bool { rawValue == "/" }

  var components: [String] {
    rawValue.split(separator: "/").map(String.init)
  }

  var depth: Int { components.count }

  /// The last component; `/` at the root.
  var name: String {
    components.last ?? "/"
  }

  var parent: GuestPath {
    let parts = components.dropLast()
    return GuestPath(normalized: parts.isEmpty ? "/" : "/" + parts.joined(separator: "/"))
  }

  /// The lowercased extension without the dot; empty when the
  /// name has none (a leading dot alone is not an extension).
  var pathExtension: String {
    let name = name
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
    return String(name[name.index(after: dot)...]).lowercased()
  }

  /// `self/name`, with `name` validated as a single component.
  func appending(_ name: String) -> GuestPath? {
    guard Self.isValidComponent(name) else { return nil }
    return GuestPath(normalized: isRoot ? "/" + name : rawValue + "/" + name)
  }

  /// `self/relative`, with `relative` normalized under `self`;
  /// nil when it would escape above `self`.
  func appending(relativePath relative: String) -> GuestPath? {
    guard !relative.hasPrefix("/") else { return nil }
    var parts = components
    for part in relative.split(separator: "/") {
      switch part {
      case ".": continue
      case "..":
        guard parts.count > depth else { return nil }
        parts.removeLast()
      default:
        guard Self.isValidComponent(String(part)) else { return nil }
        parts.append(String(part))
      }
    }
    return GuestPath(normalized: parts.isEmpty ? "/" : "/" + parts.joined(separator: "/"))
  }

  func isAncestor(of other: GuestPath) -> Bool {
    guard self != other else { return false }
    if isRoot { return true }
    return other.rawValue.hasPrefix(rawValue + "/")
  }

  func isUnder(_ ancestor: GuestPath) -> Bool {
    self == ancestor || ancestor.isAncestor(of: self)
  }

  var isUnderHome: Bool { isUnder(.home) }

  /// The path relative to `ancestor`, or nil when not under it.
  func relative(to ancestor: GuestPath) -> String? {
    guard isUnder(ancestor) else { return nil }
    if self == ancestor { return "" }
    if ancestor.isRoot { return String(rawValue.dropFirst()) }
    return String(rawValue.dropFirst(ancestor.rawValue.count + 1))
  }

  /// Top-level system folders that may never be deleted or
  /// renamed themselves. Their contents are fair game (serve
  /// runs as root), with confirmations.
  var isProtectedTopLevel: Bool {
    switch rawValue {
    case "/", "/etc", "/usr", "/bin", "/sbin", "/lib", "/home", "/root", "/proc", "/sys", "/dev":
      true
    default:
      false
    }
  }

  /// One path component: non-empty, not `.` or `..`, no slash
  /// or NUL.
  static func isValidComponent(_ name: String) -> Bool {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return !trimmed.isEmpty && trimmed != "." && trimmed != ".."
      && !name.contains("/") && !name.contains("\0")
  }

  static func normalize(_ path: String) -> String {
    var parts: [String] = []
    for part in path.split(separator: "/", omittingEmptySubsequences: true) {
      switch part {
      case ".": continue
      case "..": if !parts.isEmpty { parts.removeLast() }
      default: parts.append(String(part))
      }
    }
    return parts.isEmpty ? "/" : "/" + parts.joined(separator: "/")
  }
}
