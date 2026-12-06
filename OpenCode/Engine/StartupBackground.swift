import SwiftUI

/// The startup window's background: Apple's MeshGradient (a
/// GPU shader-backed field) drifting behind the setup column —
/// deep near-black with soft accent, blue, and violet blooms
/// in dark mode, soft light blooms on the light canvas in
/// light mode. The motion is meant to be seen: a ~10 s cycle,
/// interior points drifting ±0.12–0.15 of the field, and each
/// bloom's mix breathing ±0.08 on its own phase so the colors
/// visibly swell and recede within a few seconds of looking.
/// Text and the stage card stay legible (the card carries its
/// own material, and the blooms stay soft). Colors derive
/// from ThemePalette tokens so the field follows the app
/// theme. Reduce Motion holds a static mesh (still textured,
/// never blank); Reduce Transparency drops to the plain
/// grouped canvas. The view exists only while the startup
/// gate is on screen, so no shader work runs after entry.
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
  /// Each bloom's mix breathes ±0.08 around its base on its
  /// own phase, so the colors swell and recede instead of
  /// sitting still.
  private var base: Color { ThemePalette.groupedCanvas }
  private var deepBase: Color {
    ThemePalette.groupedCanvas.mix(with: ThemePalette.text, by: colorScheme == .dark ? 0.04 : 0.02)
  }

  private func bloom(_ hue: Color, darkMix: Double, lightMix: Double, breathe: Double) -> Color {
    let mix = min(max((colorScheme == .dark ? darkMix : lightMix) + breathe, 0.05), 0.95)
    return hue.mix(with: ThemePalette.groupedCanvas, by: mix)
  }

  // MARK: - Mesh

  /// A 4×4 mesh on a ~10 s cycle. Boundary points stay
  /// anchored so the field's frame never slides; the four
  /// interior points drift ±0.12–0.15 of the field on offset
  /// sine paths, and the three blooms breathe ±0.08 of mix
  /// on offset phases. The movement reads within a few
  /// seconds without ever sliding a bloom under the text
  /// column fast enough to distract.
  private func mesh(elapsed: TimeInterval) -> some View {
    let cycle: TimeInterval = 10
    let t = elapsed * (2 * Double.pi / cycle)
    func drift(_ phase: Double, _ amount: Double) -> Float {
      Float(sin(t + phase) * amount)
    }
    func breathe(_ phase: Double) -> Double {
      sin(t + phase) * 0.08
    }
    let accent = bloom(ThemePalette.accent, darkMix: 0.52, lightMix: 0.74, breathe: breathe(0.0))
    let blue = bloom(.blue, darkMix: 0.62, lightMix: 0.80, breathe: breathe(2.1))
    let violet = bloom(.indigo, darkMix: 0.58, lightMix: 0.78, breathe: breathe(4.2))
    let third: Float = 1.0 / 3.0
    let twoThirds: Float = 2.0 / 3.0
    return MeshGradient(
      width: 4,
      height: 4,
      points: [
        [0, 0], [third, 0], [twoThirds, 0], [1, 0],
        [0, third],
        [third + drift(0.0, 0.14), third + drift(1.3, 0.12)],
        [twoThirds + drift(2.6, 0.13), third + drift(3.9, 0.15)],
        [1, third],
        [0, twoThirds],
        [third + drift(5.1, 0.12), twoThirds + drift(0.7, 0.14)],
        [twoThirds + drift(3.3, 0.15), twoThirds + drift(4.8, 0.13)],
        [1, twoThirds],
        [0, 1], [third, 1], [twoThirds, 1], [1, 1],
      ],
      colors: [
        deepBase, violet, base, blue,
        blue, accent, violet, deepBase,
        base, violet, accent, blue,
        violet, blue, deepBase, base,
      ]
    )
  }
}
