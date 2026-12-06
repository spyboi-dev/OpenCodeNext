import SwiftUI

/// The startup gate: shown until the on-phone server answers. One calm
/// screen — the mark, the live status line, real progress, and the three
/// boot stages — with an action offered only when the person can act.
/// The gate leaves on the same frame the app enters (a `Motion.swap`
/// removal), so entry is never held back by an exit.
struct EngineStartupView: View {
  @ObservedObject var engine: EngineHost
  @State private var showingLog = false
  @State private var appeared = false
  @State private var actionTapCount = 0
  /// Bumped once per failure so the stage card shakes once and
  /// the error haptic fires once; never loops.
  @State private var failureTrigger = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var colorScheme

  /// The gate stays phone-width, centred, on an iPad (as in `AppView`).
  private static let columnWidth: CGFloat = 520

  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          Spacer(minLength: 24)
          brand
          statusBlock.padding(.top, 24)
          if showsProgress {
            progressBlock.padding(.top, 16).motionSwapTransition()
          }
          stageCard.padding(.top, 24)
          if let detailText {
            Text(detailText)
              .font(.subheadline)
              .foregroundStyle(ThemePalette.secondaryText)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.top, 16)
              .motionSwapTransition()
          }
          Spacer(minLength: 24)
        }
        .frame(maxWidth: Self.columnWidth)
        .frame(maxWidth: .infinity)
        .frame(minHeight: proxy.size.height)
        .padding(.horizontal, 24)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .background(ThemePalette.groupedCanvas.ignoresSafeArea())
    .safeAreaInset(edge: .bottom, spacing: 0) { actions }
    .animation(Motion.layout.animation(reduceMotion: reduceMotion), value: engine.phase)
    .onChange(of: isFailed) { _, failed in
      if failed && !reduceMotion { failureTrigger += 1 }
    }
    .haptic(.success, trigger: doneStageCount) { old, new in new > old }
    .haptic(.error, trigger: failureTrigger) { _, new in new > 0 }
    .onAppear { appeared = true }
    .transition(.motionSwap(reduceMotion: reduceMotion))
    .sheet(isPresented: $showingLog) { logSheet }
  }

  private func startupPressEffect() -> some View {
    modifier(StartupPressEffect())
  }

  // MARK: - Brand and status

  private var poseReduced: Bool { reduceMotion || reduceTransparency }

  private var brand: some View {
    VStack(spacing: 16) {
      Image("OpenCodeAppMark")
        .resizable()
        .scaledToFit()
        .frame(width: 56, height: 56)
        .accessibilityHidden(true)
      Text("OpenCode")
        .font(.largeTitle.weight(.semibold))
        .foregroundStyle(ThemePalette.text)
        .accessibilityAddTraits(.isHeader)
    }
    .motionPose(appeared ? .identity : .swap, reduceMotion: poseReduced)
    .animation(Motion.swap.animation(reduceMotion: reduceMotion), value: appeared)
  }

  private var isFailed: Bool {
    if case .failed = engine.phase { return true }
    return false
  }

  /// Stages currently Done; its increases fire the success haptic.
  private var doneStageCount: Int {
    [imageState, engineState, serverState].filter { $0 == .done }.count
  }

  /// The one status line: the engine's own words, or the failure
  /// headline. An install failure names the install; the reason
  /// itself rides in the detail line under the stages.
  private var statusLine: String {
    if isFailed {
      return engine.lastFailureWasInstall ? "Couldn’t install the system image" : "Couldn’t start"
    }
    return engine.statusText.isEmpty ? "Starting" : engine.statusText
  }

  private var statusBlock: some View {
    MotionSwap(statusLine) { line in
      Text(line)
        .font(isFailed ? .body.weight(.semibold) : .body)
        .foregroundStyle(isFailed ? ThemePalette.text : ThemePalette.secondaryText)
        .multilineTextAlignment(.center)
        .lineLimit(2)
    }
    .frame(maxWidth: .infinity)
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .offset(y: MotionReduce.offset(appeared ? 0 : 6, reduceMotion: reduceMotion))
    .animation(Motion.microIn.staggered(index: 1, reduceMotion: reduceMotion), value: appeared)
    .accessibilityAddTraits(.updatesFrequently)
  }

  /// The supporting line under the stages: what an update means, or why
  /// startup stopped. Nothing in the working states.
  private var detailText: String? {
    switch engine.phase {
    case .updateAvailable:
      "A newer system image is ready to install"
    case .failed(let reason):
      presentedReason(reason)
    case .installing, .starting, .running:
      nil
    }
  }

  /// A one-line status carries no trailing period.
  private func presentedReason(_ reason: String) -> String {
    var text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasSuffix(".") { text.removeLast() }
    return text
  }

  // MARK: - Progress

  private var showsProgress: Bool {
    engine.phase == .installing || engine.phase == .starting
  }

  private var clampedProgress: Double { min(max(engine.progress, 0), 1) }

  /// Percent and megabytes from the installer's real byte counts
  /// while downloading; the reported fraction's percent while the
  /// server starts. Nothing is estimated.
  private var progressDetail: String? {
    if engine.downloadBytesTotal > 0 {
      let percent = Int((Double(engine.downloadBytesReceived) / Double(engine.downloadBytesTotal) * 100).rounded())
      return "\(percent)% · \(megabytes(engine.downloadBytesReceived)) MB of \(megabytes(engine.downloadBytesTotal)) MB"
    }
    if clampedProgress > 0 {
      return "\(Int((clampedProgress * 100).rounded()))%"
    }
    return nil
  }

  private func megabytes(_ bytes: Int64) -> Int {
    Int((Double(bytes) / 1_000_000).rounded())
  }

  /// Determinate once the engine reports a fraction; indeterminate until
  /// then, so the bar never invents progress.
  private var progressBlock: some View {
    VStack(spacing: 6) {
      progressBar
      if let progressDetail {
        Text(progressDetail)
          .font(.footnote)
          .foregroundStyle(ThemePalette.tertiaryText)
          .monospacedDigit()
          .contentTransition(.numericText())
          .animation(
            reduceMotion ? Motion.reduced.animation(reduceMotion: true)
              : .spring(response: 0.4, dampingFraction: 0.88),
            value: progressDetail
          )
      }
    }
    .frame(maxWidth: .infinity)
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .animation(Motion.microIn.staggered(index: 2, reduceMotion: reduceMotion), value: appeared)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Startup progress")
    .accessibilityValue(progressDetail ?? "In progress")
    .accessibilityIdentifier("startup-progress")
  }

  /// Bytes are moving: the download reports real totals and the
  /// install is in flight. The shimmer lives only here.
  private var isDownloading: Bool {
    engine.phase == .installing && engine.downloadBytesTotal > 0
  }

  private var progressBar: some View {
    ZStack {
      if clampedProgress > 0 {
        GeometryReader { proxy in
          ZStack(alignment: .leading) {
            Capsule().fill(ThemePalette.inlineCodeFill)
            Capsule().fill(ThemePalette.accent)
              .frame(width: proxy.size.width * CGFloat(clampedProgress))
              .overlay {
                if isDownloading && !reduceMotion {
                  ProgressShimmer()
                }
              }
              .clipShape(Capsule())
          }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 4)
        .motionSwapTransition()
      } else {
        ProgressView()
          .progressViewStyle(.linear)
          .tint(ThemePalette.accent)
          .motionSwapTransition()
      }
    }
    .frame(height: 6)
    .frame(maxWidth: .infinity)
    .animation(
      reduceMotion ? Motion.reduced.animation(reduceMotion: true)
        : .spring(response: 0.45, dampingFraction: 0.9),
      value: clampedProgress
    )
  }

  // MARK: - Stages

  private enum RowState: Hashable { case pending, active, done, blocked }

  private var imageState: RowState {
    switch engine.phase {
    case .installing: .active
    case .failed: OCEngine.shared().guestImageInstalled() ? .done : .blocked
    case .starting, .updateAvailable, .running: .done
    }
  }

  private var engineState: RowState {
    switch engine.phase {
    case .starting: .active
    case .running: .done
    case .failed: .blocked
    case .installing, .updateAvailable: .pending
    }
  }

  private var serverState: RowState {
    switch engine.phase {
    case .running: .done
    case .starting: .active
    case .failed: .blocked
    case .installing, .updateAvailable: .pending
    }
  }

  private func stateWord(_ state: RowState) -> String {
    switch state {
    case .done: "Done"
    case .active: "Working"
    case .pending: "Waiting"
    case .blocked: "Failed"
    }
  }

  /// Content, not a control: an opaque grouped surface, never glass.
  private var stageCard: some View {
    VStack(spacing: 0) {
      stageRow("System image", state: imageState, index: 3)
      Divider().padding(.leading, 52)
      stageRow("Engine", state: engineState, index: 4)
      Divider().padding(.leading, 52)
      stageRow("Server", state: serverState, index: 5)
    }
    .background(ThemePalette.groupedCard, in: .rect(cornerRadius: 16))
    .overlay {
      RoundedRectangle(cornerRadius: 16).strokeBorder(ThemePalette.border, lineWidth: 0.5)
    }
    .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.08), radius: 16, y: 6)
    // One decaying shake per failure (ShipSwift Change Effects
    // technique, implemented from its documented parameters):
    // amplitude ~6pt settling to rest in under half a second.
    // Reduce Motion never bumps the trigger, so the card rests.
    .keyframeAnimator(initialValue: 0.0, trigger: failureTrigger) { content, offset in
      content.offset(x: offset)
    } keyframes: { _ in
      KeyframeTrack {
        CubicKeyframe(6, duration: 0.07)
        CubicKeyframe(-5, duration: 0.07)
        CubicKeyframe(4, duration: 0.07)
        CubicKeyframe(-3, duration: 0.07)
        CubicKeyframe(2, duration: 0.07)
        CubicKeyframe(-1, duration: 0.07)
        CubicKeyframe(0, duration: 0.06)
      }
    }
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .animation(Motion.swap.animation(reduceMotion: reduceMotion), value: appeared)
    .accessibilityIdentifier("startup-stages")
  }

  private func stageRow(_ title: String, state: RowState, index: Int) -> some View {
    HStack(spacing: 12) {
      StageSymbolView(state: state, reduceMotion: reduceMotion)
        .frame(width: 24, height: 24)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      Text(title)
        .font(.body)
        .foregroundStyle(state == .pending ? ThemePalette.secondaryText : ThemePalette.text)
      Spacer(minLength: 8)
      Text(stateWord(state))
        .font(.footnote)
        .foregroundStyle(state == .blocked ? Color.red : ThemePalette.secondaryText)
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 52)
    .animation(
      reduceMotion ? Motion.reduced.animation(reduceMotion: true)
        : .spring(response: 0.35, dampingFraction: 0.72),
      value: state
    )
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .offset(y: MotionReduce.offset(appeared ? 0 : 6, reduceMotion: reduceMotion))
    .animation(Motion.microIn.staggered(index: index, reduceMotion: reduceMotion), value: appeared)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(title)
    .accessibilityValue(stateWord(state))
  }

  /// One symbol view whose name flips with the stage, so the
  /// system symbol-replace transition morphs Waiting into Done
  /// or Failed instead of cutting; the working stage keeps its
  /// spinner. Landing on Done fires one accent ping ring
  /// (ShipSwift Change Effects technique, implemented from its
  /// documented parameters). Under Reduce Motion the flip is a
  /// plain fade and no ring plays.
  private struct StageSymbolView: View {
    let state: RowState
    let reduceMotion: Bool
    @State private var pingTrigger = 0

    var body: some View {
      ZStack {
        if state == .active {
          ProgressView()
            .controlSize(.small)
            .tint(ThemePalette.accent)
            .transition(.opacity)
        } else {
          Image(systemName: symbolName)
            .font(.title3)
            .foregroundStyle(symbolColor)
            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace.downUp))
            .transition(.opacity)
        }
        if pingTrigger > 0 && !reduceMotion {
          Circle()
            .strokeBorder(ThemePalette.accent, lineWidth: 1.5)
            .frame(width: 22, height: 22)
            .keyframeAnimator(initialValue: PingValues(), trigger: pingTrigger) { content, values in
              content
                .scaleEffect(values.scale)
                .opacity(values.opacity)
            } keyframes: { _ in
              KeyframeTrack(\.scale) {
                CubicKeyframe(0.6, duration: 0.01)
                CubicKeyframe(1.9, duration: 0.55)
              }
              KeyframeTrack(\.opacity) {
                CubicKeyframe(0.75, duration: 0.01)
                CubicKeyframe(0, duration: 0.55)
              }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .onChange(of: state) { _, newState in
        if newState == .done && !reduceMotion { pingTrigger += 1 }
      }
    }

    private struct PingValues {
      var scale: CGFloat = 0.6
      var opacity: Double = 0
    }

    private var symbolName: String {
      switch state {
      case .done: "checkmark.circle.fill"
      case .blocked: "exclamationmark.circle.fill"
      case .pending, .active: "circle"
      }
    }

    private var symbolColor: Color {
      switch state {
      case .done: ThemePalette.accent
      case .blocked: .red
      case .pending, .active: ThemePalette.tertiaryText
      }
    }
  }

  // MARK: - Actions

  /// An action appears only when the person can act. Log is always there,
  /// quiet, for the states where waiting is the only move.
  private var actions: some View {
    VStack(spacing: 12) {
      switch engine.phase {
      case .updateAvailable:
        primaryAction("Update", identifier: "startup-update") { engine.updateTapped() }
          .motionSwapTransition()
        HStack(spacing: 12) {
          secondaryAction("Start", identifier: "startup-start") { engine.startAsIsTapped() }
          logButton
        }
        .motionSwapTransition()
      case .failed:
        primaryAction("Try Again", identifier: "startup-retry") { engine.retryTapped() }
          .motionSwapTransition()
        logButton.motionSwapTransition()
      case .installing, .starting, .running:
        logButton.motionSwapTransition()
      }
    }
    .frame(maxWidth: Self.columnWidth)
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 24)
    .padding(.top, 12)
    .padding(.bottom, 16)
    .background(ThemePalette.groupedCanvas)
    .overlay(alignment: .top) { Divider() }
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .animation(Motion.microIn.staggered(index: 6, reduceMotion: reduceMotion), value: appeared)
    .haptic(.tap, trigger: actionTapCount)
  }

  private func primaryAction(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
    Button {
      actionTapCount += 1
      action()
    } label: {
      Text(title)
        .font(.headline)
        .frame(maxWidth: .infinity)
    }
    .openCodePrimaryButton()
    .tint(ThemePalette.sendButtonBackground)
    .foregroundStyle(ThemePalette.sendButtonForeground)
    .startupPressEffect()
    .accessibilityIdentifier(identifier)
  }

  /// Secondary actions hug their content at normal height: a quiet
  /// pill beside the primary action, never a full-width slab.
  private func secondaryAction(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
    Button {
      actionTapCount += 1
      action()
    } label: {
      Text(title)
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }
    .openCodeSecondaryButton()
    .startupPressEffect()
    .accessibilityIdentifier(identifier)
  }

  private var logButton: some View {
    secondaryAction("Log", identifier: "startup-log") { showingLog = true }
  }

  // MARK: - Log

  /// A slow, low-contrast shine sweeping the progress fill while
  /// bytes move (ShipSwift SWShimmer technique, implemented from
  /// its documented parameters). Present only while downloading;
  /// Reduce Motion removes it at the call site.
  private struct ProgressShimmer: View {
    @State private var phase: CGFloat = -1

    var body: some View {
      GeometryReader { proxy in
        LinearGradient(
          colors: [.clear, .white.opacity(0.22), .clear],
          startPoint: .leading,
          endPoint: .trailing
        )
        .frame(width: proxy.size.width * 0.45)
        .offset(x: phase * proxy.size.width)
        .onAppear {
          withAnimation(.linear(duration: 1.6).repeatForever(autoreverses: false)) {
            phase = 1.6
          }
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }

  // MARK: - Press feedback

  // Adapted from SwiftMotion by ajagatobby (MIT): the Elastic
  // Pill press — a small scale dip under the finger and a spring
  // back on release — reduced to this screen's scale and kept
  // quiet. The glass button styles keep Apple's own interaction
  // underneath; this adds the spring the finger feels. Under
  // Reduce Motion the press dims instead of scaling.
  private struct StartupPressEffect: ViewModifier {
    @GestureState private var pressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
      content
        .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
        .opacity(pressed && reduceMotion ? MotionPress.reducedOpacity : 1)
        .animation(
          reduceMotion ? Motion.reduced.animation(reduceMotion: true)
            : .spring(response: 0.32, dampingFraction: 0.58),
          value: pressed
        )
        .simultaneousGesture(
          DragGesture(minimumDistance: 0)
            .updating($pressed) { _, state, _ in state = true }
        )
    }
  }

  private var logSheet: some View {
    NavigationStack {
      ScrollView {
        Text(engine.engineLogText())
          .font(.system(.footnote, design: .monospaced))
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding()
      }
      .navigationTitle("Log")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Copy") { engine.copyEngineLog() }
        }
        ToolbarItem(placement: .cancellationAction) {
          Button("Done") { showingLog = false }
        }
      }
    }
  }
}
