// Adapted from ShipSwift by signerlabs, MIT License.
// Source: ShipSwift/SWPackage/SWAnimation/SWChangeEffect.swift
// (swShake, swPing) and SWShimmer.swift (sweeping band), copied
// 2026-12-06 from signerlabs/ShipSwift (MIT). Only the effects
// the startup window uses are taken; haptics stay on the app's
// haptics dependency, and Reduce Motion gating lives at the
// call sites in EngineStartupView.

import SwiftUI

// MARK: - Shake (SWChangeEffect.swift)

extension View {
  /// Shakes the view horizontally with decaying amplitude when
  /// `trigger` changes. Classic "wrong password" feedback.
  func swShake(trigger: some Equatable, amplitude: Double = 9) -> some View {
    keyframeAnimator(
      initialValue: 0.0,
      trigger: trigger
    ) { content, offset in
      content.offset(x: offset)
    } keyframes: { _ in
      KeyframeTrack {
        CubicKeyframe(-amplitude, duration: 0.06)
        CubicKeyframe(amplitude * 0.9, duration: 0.07)
        CubicKeyframe(-amplitude * 0.7, duration: 0.07)
        CubicKeyframe(amplitude * 0.5, duration: 0.07)
        CubicKeyframe(-amplitude * 0.3, duration: 0.07)
        CubicKeyframe(0.0, duration: 0.08)
      }
    }
  }
}

// MARK: - Ping (SWChangeEffect.swift)

/// Keyframe state for one ping ring.
private struct SWPingRingState {
  var scale: Double = 1
  var opacity: Double = 0
}

/// One expanding ring; `delay` staggers rings within a burst.
private struct SWPingRing: View {
  let fire: Int
  let delay: Double
  let color: Color

  var body: some View {
    Circle()
      .stroke(color, lineWidth: 2)
      .keyframeAnimator(
        initialValue: SWPingRingState(),
        trigger: fire
      ) { content, state in
        content
          .scaleEffect(state.scale)
          .opacity(state.opacity)
      } keyframes: { _ in
        KeyframeTrack(\.scale) {
          LinearKeyframe(1.0, duration: delay)
          CubicKeyframe(2.4, duration: 0.9)
        }
        KeyframeTrack(\.opacity) {
          LinearKeyframe(0.0, duration: delay)
          LinearKeyframe(0.7, duration: 0.05)
          LinearKeyframe(0.0, duration: 0.85)
        }
      }
  }
}

private struct SWPingModifier<Trigger: Equatable>: ViewModifier {
  let trigger: Trigger
  let color: Color
  let rings: Int

  @State private var fireCount = 0

  func body(content: Content) -> some View {
    content
      .background {
        ZStack {
          ForEach(0..<rings, id: \.self) { index in
            SWPingRing(
              fire: fireCount,
              delay: Double(index) * 0.18,
              color: color
            )
          }
        }
        .allowsHitTesting(false)
      }
      .onChange(of: trigger) {
        fireCount += 1
      }
  }
}

extension View {
  /// Radiates expanding rings from behind the view when `trigger`
  /// changes. Great on notification bells and record buttons.
  func swPing(
    trigger: some Equatable,
    color: Color = .accentColor,
    rings: Int = 2
  ) -> some View {
    modifier(SWPingModifier(trigger: trigger, color: color, rings: rings))
  }
}

// MARK: - Shimmer band (SWShimmer.swift)

/// The sweeping light band from SWShimmer, as an overlay the
/// startup progress fill clips to its capsule: a translucent
/// band crosses in a continuous loop while the view is mounted.
/// Mount it only while the effect should run.
struct SWShimmerBand: View {
  var duration: Double = 2.0
  var delay: Double = 1.0

  @State private var animate = false

  private var gradient: LinearGradient {
    LinearGradient(
      colors: [
        .clear,
        .clear,
        .white.opacity(0.35),
        .clear,
        .clear
      ],
      startPoint: .topLeading,
      endPoint: .bottomTrailing
    )
  }

  var body: some View {
    GeometryReader { geo in
      let bandWidth = geo.size.width * 0.5
      gradient
        .frame(width: bandWidth)
        // Start fully off-screen left, end fully off-screen right
        .offset(x: animate ? geo.size.width + bandWidth : -bandWidth * 1.5)
        .animation(
          .linear(duration: duration)
            .delay(delay)
            .repeatForever(autoreverses: false),
          value: animate
        )
    }
    .clipped()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .task {
      // Wait ~0.1 s so layout settles before the repeating animation starts
      try? await Task.sleep(nanoseconds: 100_000_000)
      animate = true
    }
  }
}
