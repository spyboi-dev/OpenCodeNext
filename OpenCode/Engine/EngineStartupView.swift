import SwiftUI

/// The startup gate: shown until the on-phone server answers.
/// Laid out as an Apple setup screen — the app mark in an
/// icon-style glass tile in the upper third, the wordmark and
/// one status line under it, real progress, the three boot
/// stages as an inset grouped list on a system material, and
/// the actions in the bottom safe area, offered only when the
/// person can act. The gate leaves on the same frame the app
/// enters (a `Motion.swap` removal), so entry is never held
/// back by an exit.
struct EngineStartupView: View {
  @ObservedObject var engine: EngineHost
  @State private var showingLog = false
  @State private var logText = ""
  @State private var appeared = false
  @State private var actionTapCount = 0
  /// Bumped once per failure so the stage card shakes once and
  /// the error haptic fires once; never loops.
  @State private var failureTrigger = 0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  /// The gate stays phone-width, centred, on an iPad (as in `AppView`).
  private static let columnWidth: CGFloat = 520
  /// Setup-screen side margins; the column breathes on the
  /// 8 pt grid inside them.
  private static let sideMargin: CGFloat = 24

  var body: some View {
    GeometryReader { proxy in
      ScrollView {
        VStack(spacing: 0) {
          // Content starts in the upper third, as on Apple's
          // setup screens; the flexible space below the card
          // hands the bottom to the action stack.
          Spacer(minLength: max(48, proxy.size.height * 0.10))
          brand
          statusBlock.padding(.top, 16)
          if showsProgress {
            progressBlock.padding(.top, 16).motionSwapTransition()
          }
          stageCard.padding(.top, 24)
          if let detailText {
            Text(detailText)
              .font(.footnote)
              .foregroundStyle(ThemePalette.secondaryText)
              .fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.top, 12)
              .motionSwapTransition()
          }
          Spacer(minLength: 24)
        }
        .frame(maxWidth: Self.columnWidth)
        .frame(maxWidth: .infinity)
        .frame(minHeight: proxy.size.height)
        .padding(.horizontal, Self.sideMargin)
      }
      .scrollBounceBehavior(.basedOnSize)
    }
    .background(StartupBackground().ignoresSafeArea())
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

  // MARK: - Brand and status

  private struct MarkGlow {
    var scale: CGFloat = 0.8
    var opacity: Double = 0
  }

  private var poseReduced: Bool { reduceMotion || reduceTransparency }

  /// The mark as an app-icon tile: a 72 pt continuous-corner
  /// square on Liquid Glass with the glyph centred and a
  /// subtle inner highlight — no drop-shadow slab. Under
  /// Reduce Transparency the tile is the solid grouped card.
  private var brand: some View {
    VStack(spacing: 16) {
      markTile
        .frame(width: 72, height: 72)
      .background {
        // One soft accent glow sweep behind the tile on
        // appear, then rest: a breath, not a light show.
        // Reduce Motion keeps the tile plain.
        if !reduceMotion {
          Circle()
            .fill(
              RadialGradient(
                colors: [ThemePalette.accent.opacity(0.32), .clear],
                center: .center,
                startRadius: 4,
                endRadius: 72
              )
            )
            .frame(width: 144, height: 144)
            .keyframeAnimator(initialValue: MarkGlow(), trigger: appeared) { content, glow in
              content
                .scaleEffect(glow.scale)
                .opacity(glow.opacity)
            } keyframes: { _ in
              KeyframeTrack(\.scale) {
                CubicKeyframe(0.8, duration: 0.01)
                CubicKeyframe(1.15, duration: 1.1)
              }
              KeyframeTrack(\.opacity) {
                CubicKeyframe(0, duration: 0.01)
                CubicKeyframe(1, duration: 0.35)
                CubicKeyframe(0, duration: 0.75)
              }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
      .accessibilityHidden(true)
      Text("OpenCode")
        .font(.title.weight(.bold))
        .foregroundStyle(ThemePalette.text)
        .accessibilityAddTraits(.isHeader)
    }
    // Entrance: the tile arrives at the swap pose (scale
    // 0.96, faded) and settles to identity; the rows below
    // fade up on the stagger. Under Reduce Motion the whole
    // column is simply present.
    .motionPose(appeared ? .identity : .swap, reduceMotion: poseReduced)
    .animation(Motion.swap.animation(reduceMotion: reduceMotion), value: appeared)
  }

  private var markTile: some View {
    let tile = RoundedRectangle(cornerRadius: 16, style: .continuous)
    let glyph = Image("OpenCodeAppMark")
      .resizable()
      .scaledToFit()
      .frame(width: 40, height: 40)
      .frame(width: 72, height: 72)
    return Group {
      if reduceTransparency {
        glyph.background(tile.fill(ThemePalette.groupedCard))
      } else {
        glyph.openCodeGlass(in: tile)
      }
    }
    .overlay {
      // Inner highlight: a whisper of light from the top
      // edge, the way a real app icon catches it.
      tile.fill(
        LinearGradient(
          colors: [.white.opacity(colorScheme == .dark ? 0.10 : 0.35), .clear],
          startPoint: .top,
          endPoint: .center
        )
      )
      .allowsHitTesting(false)
    }
    .overlay {
      tile.strokeBorder(ThemePalette.border, lineWidth: 0.5)
    }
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
  /// itself rides in the footnote under the stages.
  private var statusLine: String {
    if isFailed {
      // The headline names the stage that failed; the
      // specific reason rides in the footnote. A bridge
      // failure must not headline as a download failure
      // (2026-12-08).
      switch engine.lastFailureStage {
      case .install: return "Couldn’t install the system image"
      case .download: return "Couldn’t download the tools"
      case .tools: return "Couldn’t install the tools"
      case .bridge: return "Couldn’t start the server connection"
      case .server: return "Couldn’t start the server"
      default: return "Couldn’t start"
      }
    }
    return engine.statusText.isEmpty ? "Starting" : engine.statusText
  }

  private var statusBlock: some View {
    MotionSwap(statusLine) { line in
      Text(line)
        .font(isFailed ? .subheadline.weight(.semibold) : .subheadline)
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

  /// The footnote under the stages: what an update means, or why
  /// startup stopped. Nothing in the working states.
  private var detailText: String? {
    switch engine.phase {
    case .updateAvailable:
      updateDetailText
    case .failed(let reason):
      presentedReason(reason)
    case .installing, .starting, .running:
      nil
    }
  }

  /// The update's download size, named plainly.
  private var updateDetailText: String {
    let bytes = engine.updateDownloadBytes
    guard bytes > 0 else { return "A newer system image is ready to install" }
    let size = bytes < 1_000_000 ? "\(max(1, Int(bytes / 1000))) KB" : "\(megabytes(bytes)) MB"
    return "Download · \(size)"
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
    VStack(spacing: 8) {
      progressBar
      if let progressDetail {
        Text(progressDetail)
          .font(.footnote)
          .foregroundStyle(ThemePalette.secondaryText)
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

  /// Bytes are moving: a download reports real totals (the
  /// image install, or the tools download during start).
  /// The shimmer lives only here.
  private var isDownloading: Bool {
    (engine.phase == .installing || engine.phase == .starting) && engine.downloadBytesTotal > 0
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
                  SWShimmerBand(duration: 1.6, delay: 0.4)
                }
              }
              .clipShape(Capsule())
          }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 5)
        .motionSwapTransition()
      } else {
        ProgressView()
          .progressViewStyle(.linear)
          .tint(ThemePalette.accent)
          .motionSwapTransition()
      }
    }
    .frame(height: 5)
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

  /// The stages as an inset grouped list on a system
  /// material: continuous 20 pt corners, hairline separators
  /// inset to the titles, no shadow slab. Under Reduce
  /// Transparency the material gives way to the solid
  /// grouped card.
  private var stageCard: some View {
    VStack(spacing: 0) {
      stageRow("System image", state: imageState, index: 3)
      Divider().padding(.leading, 56)
      stageRow("Engine", state: engineState, index: 4)
      Divider().padding(.leading, 56)
      stageRow("Server", state: serverState, index: 5)
    }
    .background {
      if reduceTransparency {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(ThemePalette.groupedCard)
      } else {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
          .fill(.regularMaterial)
      }
    }
    .overlay {
      RoundedRectangle(cornerRadius: 20, style: .continuous)
        .strokeBorder(ThemePalette.border, lineWidth: 0.5)
    }
    // One decaying shake per failure (ShipSwift swShake, adapted
    // in StartupChangeEffects.swift): amplitude 6pt. Reduce
    // Motion never bumps the trigger, so the card rests.
    .swShake(trigger: failureTrigger, amplitude: 6)
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .animation(Motion.swap.animation(reduceMotion: reduceMotion), value: appeared)
    .accessibilityIdentifier("startup-stages")
  }

  private func stageRow(_ title: String, state: RowState, index: Int) -> some View {
    HStack(spacing: 12) {
      StageSymbolView(state: state, reduceMotion: reduceMotion)
        .frame(width: 28, height: 28)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      Text(title)
        .font(.body.weight(.medium))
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
  /// (ShipSwift swPing, adapted in StartupChangeEffects.swift).
  /// Under Reduce Motion the flip is a plain fade and no ring
  /// plays.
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
            .font(.system(size: 20))
            .foregroundStyle(symbolColor)
            .contentTransition(reduceMotion ? .opacity : .symbolEffect(.replace.downUp))
            .transition(.opacity)
        }
      }
      .swPing(trigger: pingTrigger, color: ThemePalette.accent, rings: 1)
      .onChange(of: state) { _, newState in
        if newState == .done && !reduceMotion { pingTrigger += 1 }
      }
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
        secondaryRow.motionSwapTransition()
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
    .padding(.horizontal, Self.sideMargin)
    .padding(.top, 12)
    .padding(.bottom, 16)
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .animation(Motion.microIn.staggered(index: 6, reduceMotion: reduceMotion), value: appeared)
    .haptic(.tap, trigger: actionTapCount)
  }

  /// Start and Log share the secondary row at equal width;
  /// at accessibility text sizes they stack so neither label
  /// squeezes.
  private var secondaryRow: some View {
    Group {
      if dynamicTypeSize.isAccessibilitySize {
        VStack(spacing: 12) {
          secondaryAction("Start", identifier: "startup-start", fillsWidth: true) { engine.startAsIsTapped() }
          secondaryAction("Log", identifier: "startup-log", fillsWidth: true) { showingLog = true }
        }
      } else {
        HStack(spacing: 12) {
          secondaryAction("Start", identifier: "startup-start", fillsWidth: true) { engine.startAsIsTapped() }
          secondaryAction("Log", identifier: "startup-log", fillsWidth: true) { showingLog = true }
        }
      }
    }
  }

  /// The primary action at Apple's standard height: a
  /// glassProminent capsule 50 pt tall (a 34 pt label inside
  /// the regular control size's insets), headline semibold,
  /// full width within the margins. The regular size is set
  /// inside the shared style so it wins over the style's
  /// large default — the pattern `requestPermissionButtonShape`
  /// uses. The label is a minimum height, so accessibility
  /// text sizes grow the capsule instead of clipping.
  private func primaryAction(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
    Button {
      actionTapCount += 1
      action()
    } label: {
      Text(title)
        .font(.headline.weight(.semibold))
        .frame(maxWidth: .infinity)
        .frame(minHeight: 34)
    }
    .controlSize(.regular)
    .openCodePrimaryButton()
    .tint(ThemePalette.sendButtonBackground)
    .foregroundStyle(ThemePalette.sendButtonForeground)
    .modifier(StartupPressEffect())
    .accessibilityIdentifier(identifier)
  }

  /// A secondary action: a glass capsule 44 pt tall (a 28 pt
  /// label inside the regular control size's insets),
  /// subheadline semibold. `fillsWidth` stretches the capsule
  /// to its share of the row; alone (Log while waiting) it
  /// hugs its label, centred.
  private func secondaryAction(_ title: String, identifier: String, fillsWidth: Bool = false, action: @escaping () -> Void) -> some View {
    Button {
      actionTapCount += 1
      action()
    } label: {
      Text(title)
        .font(.subheadline.weight(.semibold))
        .padding(.horizontal, 16)
        .frame(maxWidth: fillsWidth ? .infinity : nil)
        .frame(minHeight: 28)
    }
    .controlSize(.regular)
    .openCodeSecondaryButton()
    .modifier(StartupPressEffect())
    .accessibilityIdentifier(identifier)
  }

  private var logButton: some View {
    secondaryAction("Log", identifier: "startup-log") { showingLog = true }
      .frame(maxWidth: .infinity)
  }

  // MARK: - Log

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
      ScrollViewReader { proxy in
        ScrollView {
          Text(logText.isEmpty ? "No log yet" : logText)
            .font(.system(.footnote, design: .monospaced))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .id("log-bottom")
        }
        .onAppear {
          logText = engine.engineLogText()
          proxy.scrollTo("log-bottom", anchor: .bottom)
        }
        .onChange(of: logText) { _, _ in
          proxy.scrollTo("log-bottom", anchor: .bottom)
        }
        .task {
          // Live tail while the sheet is open: the boot
          // writes lines every second or so, and a frozen
          // snapshot hides exactly the lines that matter.
          while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { break }
            let fresh = engine.engineLogText()
            if fresh != logText { logText = fresh }
          }
        }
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
