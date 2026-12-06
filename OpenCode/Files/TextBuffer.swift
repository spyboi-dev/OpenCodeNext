import Foundation

/// Layer 6 of the in-app file manager: the text editor's
/// buffer, separate from its view (kilo principles). Load is
/// size-capped with a binary sniff; dirty tracking, save
/// through the backend, find-in-file, and line/column all
/// live here. The SwiftUI view only binds to the buffer.
nonisolated struct TextBuffer: Equatable, Sendable {
  var path: GuestPath
  private(set) var loadedText: String
  var text: String
  private(set) var findQuery = ""
  private(set) var findMatches: [Range<String.Index>] = []
  private(set) var currentMatch: Int?

  static let loadCapBytes: Int64 = 2_000_000
  static let sniffBytes = 8_192

  init(path: GuestPath, text: String) {
    self.path = path
    self.loadedText = text
    self.text = text
  }

  var isDirty: Bool { text != loadedText }

  var lineCount: Int {
    text.isEmpty ? 1 : text.split(separator: "\n", omittingEmptySubsequences: false).count
  }

  /// Loads a file through the backend: size-capped, then a
  /// binary sniff (a NUL byte in the first 8 KB means it is
  /// not text) and a UTF-8 decode.
  static func load(
    backend: FileBackend,
    server: OpenCodeServer,
    path: GuestPath
  ) async throws(FileBackendError) -> TextBuffer {
    let data = try await backend.read(server, path, loadCapBytes)
    guard !isBinary(data) else {
      throw FileBackendError.server(status: nil, message: "This file isn’t text.")
    }
    guard let text = String(data: data, encoding: .utf8) else {
      throw FileBackendError.server(status: nil, message: "This file isn’t text.")
    }
    return TextBuffer(path: path, text: text)
  }

  static func isBinary(_ data: Data) -> Bool {
    data.prefix(sniffBytes).contains(0)
  }

  /// Saves through the backend write; on success the buffer
  /// is clean.
  mutating func save(backend: FileBackend, server: OpenCodeServer) async throws(FileBackendError) {
    try await backend.write(server, path, Data(text.utf8))
    loadedText = text
    refreshFind()
  }

  // MARK: Find

  mutating func setFindQuery(_ query: String) {
    findQuery = query
    refreshFind()
    currentMatch = findMatches.isEmpty ? nil : 0
  }

  private mutating func refreshFind() {
    findMatches = Self.matches(of: findQuery, in: text)
    if let currentMatch, currentMatch >= findMatches.count {
      self.currentMatch = findMatches.isEmpty ? nil : findMatches.count - 1
    }
  }

  static func matches(of query: String, in text: String) -> [Range<String.Index>] {
    guard !query.isEmpty else { return [] }
    var result: [Range<String.Index>] = []
    var searchFrom = text.startIndex
    while let range = text.range(of: query, options: [.caseInsensitive], range: searchFrom..<text.endIndex) {
      result.append(range)
      searchFrom = range.upperBound == range.lowerBound
        ? text.index(after: range.upperBound)
        : range.upperBound
      if searchFrom >= text.endIndex { break }
    }
    return result
  }

  var currentMatchRange: Range<String.Index>? {
    guard let currentMatch, findMatches.indices.contains(currentMatch) else { return nil }
    return findMatches[currentMatch]
  }

  mutating func findNext() {
    guard !findMatches.isEmpty else { return }
    currentMatch = ((currentMatch ?? -1) + 1) % findMatches.count
  }

  mutating func findPrevious() {
    guard !findMatches.isEmpty else { return }
    currentMatch = ((currentMatch ?? 0) - 1 + findMatches.count) % findMatches.count
  }

  /// 1-based line and column of a character offset.
  func lineAndColumn(atOffset offset: Int) -> (line: Int, column: Int) {
    let clamped = max(0, min(offset, text.count))
    let prefix = text.prefix(clamped)
    let line = prefix.filter { $0 == "\n" }.count + 1
    let column = prefix.split(separator: "\n", omittingEmptySubsequences: false).last?.count ?? 0
    return (line, column + 1)
  }

  /// 1-based line and column of the current find match.
  var currentMatchPosition: (line: Int, column: Int)? {
    guard let range = currentMatchRange else { return nil }
    return lineAndColumn(atOffset: text.distance(from: text.startIndex, to: range.lowerBound))
  }
}
