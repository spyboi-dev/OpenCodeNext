// Adapted from ShipSwift by signerlabs, MIT License.
// Source: ShipSwift/SWPackage/SWAnimation/SWMetal/SWGrainGradient.swift
// (renderer only; the demo controls sheet is not taken). The
// palette, frame cap, and accessibility behavior are this app's:
// colors derive from ThemePalette tokens so light mode gets a
// light field, the timeline caps at 30 fps, Reduce Motion
// freezes time, and Reduce Transparency removes the shader.

import SwiftUI

/// The startup window's background: a slow tri-color grain
/// gradient (Metal stitchable shader, StartupGrainGradient.metal)
/// behind the approved layout. Near-canvas colors with a subtle
/// accent drift keep text and the stage card fully legible; the
/// card keeps its solid surface. The view exists only while the
/// startup gate is on screen, so no shader work runs after entry.
struct StartupBackground: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.scenePhase) private var scenePhase

  @State private var start: Date = .now

  /// Canvas-dominant palette: the grouped canvas carries the
  /// field, the accent tints two drifting regions at low weight.
  /// Tokens resolve per color scheme, so light mode stays light.
  private var color1: Color { ThemePalette.groupedCanvas }
  private var color2: Color { ThemePalette.groupedCanvas.mix(with: ThemePalette.accent, by: 0.16) }
  private var color3: Color { ThemePalette.groupedCanvas.mix(with: ThemePalette.accent, by: 0.07) }

  var body: some View {
    if reduceTransparency {
      ThemePalette.groupedCanvas
    } else if reduceMotion {
      // One frozen frame: the field without the drift.
      shaderView(elapsed: 12)
    } else {
      TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: scenePhase != .active)) { ctx in
        shaderView(elapsed: Float(ctx.date.timeIntervalSince(start)))
      }
    }
  }

  private func shaderView(elapsed: Float) -> some View {
    // Base layer is color1 so the first frame matches the field
    // tone before the shader runs — avoids any black flash.
    color1
      .colorEffect(
        ShaderLibrary.startupGrainGradient(
          .boundingRect,
          .float(elapsed),
          .float(0.55),
          .float(1.2),
          .float(0.035),
          .float(0.85),
          .color(color1),
          .color(color2),
          .color(color3)
        )
      )
  }
}
