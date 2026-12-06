import SwiftUI

/// The startup window's background: Apple's MeshGradient (a
/// GPU shader-backed field) drifting slowly behind the setup
/// column — deep near-black with soft accent, blue, and violet
/// blooms in dark mode, soft light blooms on the light canvas
/// in light mode. Clearly visible but calm: a ~20 s cycle, so
/// a screenshot differs from flat black and motion reads over
/// a few seconds, while text and the stage card stay legible
/// (the card carries its own material). Colors derive from
/// ThemePalette tokens so the field follows the app theme.
/// Reduce Motion holds a static mesh (still textured, never
/// blank); Reduce Transparency drops to the plain grouped
/// canvas. The view exists only while the startup gate is on
/// screen, so no shader work runs after entry.
struct StartupBackground: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.colorScheme) private var colorScheme

  @State private var start: Date = .now

  var body: some View {
    if reduceTransparency {
      ThemePalette.groupedCanvas
    } else if reduceMotion {
      mesh(elapsed: 0)
    } else {
      TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: scenePhase != .active)) { ctx in
        mesh(elapsed: ctx.date.timeIntervalSince(start))
      }
    }
  }

  // MARK: - Palette

  /// The canvas carries the field's base; the blooms are the
  /// accent and two neighbouring hues mixed toward the canvas
  /// far enough to stay soft, near enough to stay visible.
  /// Dark mode mixes less (blooms glow against near-black);
  /// light mode mixes more (pastel on the light canvas).
  private var base: Color { ThemePalette.groupedCanvas }
  private var deepBase: Color {
    ThemePalette.groupedCanvas.mix(with: ThemePalette.text, by: colorScheme == .dark ? 0.04 : 0.02)
  }
  private var accentBloom: Color {
    ThemePalette.accent.mix(with: ThemePalette.groupedCanvas, by: colorScheme == .dark ? 0.52 : 0.74)
  }
  private var blueBloom: Color {
    Color.blue.mix(with: ThemePalette.groupedCanvas, by: colorScheme == .dark ? 0.62 : 0.80)
  }
  private var violetBloom: Color {
    Color.indigo.mix(with: ThemePalette.groupedCanvas, by: colorScheme == .dark ? 0.58 : 0.78)
  }

  // MARK: - Mesh

  /// A 3×3 mesh: canvas corners, blooms at the edges and
  /// centre. The five interior points drift on slow sine
  /// paths (~20 s cycle, ±0.05 of the field), so the blooms
  /// breathe without ever sliding under the text column fast
  /// enough to distract.
  private func mesh(elapsed: TimeInterval) -> some View {
    let t = elapsed * (2 * Double.pi / 20)
    func drift(_ phase: Double, _ amount: Double) -> Float {
      Float(sin(t + phase) * amount)
    }
    return MeshGradient(
      width: 3,
      height: 3,
      points: [
        [0, 0], [0.5 + drift(0.0, 0.05), 0], [1, 0],
        [0, 0.45 + drift(1.7, 0.04)],
        [0.5 + drift(3.1, 0.06), 0.5 + drift(0.8, 0.05)],
        [1, 0.55 + drift(4.4, 0.04)],
        [0, 1], [0.5 + drift(2.3, 0.05), 1], [1, 1],
      ],
      colors: [
        deepBase, violetBloom, base,
        blueBloom, accentBloom, deepBase,
        base, blueBloom, deepBase,
      ]
    )
  }
}
