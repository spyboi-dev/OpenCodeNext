import Foundation
import Testing
@testable import OpenCode

/// The Log sheet renders a bounded tail of the full log:
/// a SwiftUI Text holding the whole guest console renders
/// blank, so the sheet shows the last 64 KB, cut on a
/// line boundary, with terminal escapes stripped. Copy
/// still carries the full text.
@Suite struct EngineLogTailTests {
  @Test func shortLogPassesThrough() {
    let text = "=== Engine log ===\n[13:55:27] Guest up\n"
    #expect(EngineHost.logTailText(from: text) == text)
  }

  @Test func emptyLogStaysEmpty() {
    #expect(EngineHost.logTailText(from: "") == "")
  }

  @Test func ansiEscapesAndCarriageReturnsAreStripped() {
    let raw = "\u{1B}[?2004htermx@iphone:~$ \u{1B}[?2004l\r\n\u{1B}[0;32mOK\u{1B}[0m done\r\n\u{1B}]0;title\u{07}after\n"
    #expect(EngineHost.logTailText(from: raw) == "termx@iphone:~$ \nOK done\nafter\n")
  }

  @Test func twoMegabyteLogKeepsTheLastLinesWithinTheByteBound() {
    var full = ""
    for i in 0..<40000 {
      full += "line \(i) \u{1B}[31mred\u{1B}[0m padding padding padding\n"
    }
    #expect(full.utf8.count > 2_000_000)
    let tail = EngineHost.logTailText(from: full)
    // Bounded: the omitted-note plus at most 64 KB of log.
    #expect(tail.utf8.count <= 65536 + 64)
    #expect(tail.hasPrefix("(... earlier log omitted — Copy has the full log)\n"))
    // Cut on a line boundary: the first kept line is whole.
    let firstKept = tail.split(separator: "\n")[1]
    #expect(firstKept.hasPrefix("line "))
    #expect(firstKept.hasSuffix("padding"))
    // The last line survives, escapes stripped.
    #expect(tail.hasSuffix("line 39999 red padding padding padding\n"))
    #expect(!tail.contains("\u{1B}"))
    // Every kept log line is a suffix of the source lines:
    // no line is cut in half.
    let sourceLines = Set(full.split(separator: "\n").map { EngineHost.stripANSI(String($0)) })
    for line in tail.split(separator: "\n").dropFirst() {
      #expect(sourceLines.contains(String(line)))
    }
  }

  @Test func customBoundIsRespected() {
    let full = (0..<100).map { "row \($0)\n" }.joined()
    let tail = EngineHost.logTailText(from: full, maxBytes: 64)
    #expect(tail.hasSuffix("row 99\n"))
    #expect(tail.utf8.count <= 64 + 64)
  }
}
