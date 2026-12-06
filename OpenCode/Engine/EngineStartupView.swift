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
    .onAppear { appeared = true }
    .transition(.motionSwap(reduceMotion: reduceMotion))
    .sheet(isPresented: $showingLog) { logSheet }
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

  /// The one status line: the engine's own words, or the failure headline.
  private var statusLine: String {
    if isFailed { return "Couldn’t start" }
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

  /// Determinate once the engine reports a fraction; indeterminate until
  /// then, so the bar never invents progress.
  private var progressBlock: some View {
    ZStack {
      if clampedProgress > 0 {
        GeometryReader { proxy in
          ZStack(alignment: .leading) {
            Capsule().fill(ThemePalette.inlineCodeFill)
            Capsule().fill(ThemePalette.accent)
              .frame(width: proxy.size.width * CGFloat(clampedProgress))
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
    .animation(Motion.swap.animation(reduceMotion: reduceMotion), value: clampedProgress)
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .animation(Motion.microIn.staggered(index: 2, reduceMotion: reduceMotion), value: appeared)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Startup progress")
    .accessibilityValue(clampedProgress > 0 ? "\(Int(clampedProgress * 100)) percent" : "In progress")
    .accessibilityIdentifier("startup-progress")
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
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .animation(Motion.swap.animation(reduceMotion: reduceMotion), value: appeared)
    .accessibilityIdentifier("startup-stages")
  }

  private func stageRow(_ title: String, state: RowState, index: Int) -> some View {
    HStack(spacing: 12) {
      MotionSwap(state) { current in
        stageSymbol(current)
      }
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
    .animation(Motion.swap.animation(reduceMotion: reduceMotion), value: state)
    .opacity(appeared ? 1 : 0)
    .allowsHitTesting(appeared)
    .accessibilityHidden(!appeared)
    .offset(y: MotionReduce.offset(appeared ? 0 : 6, reduceMotion: reduceMotion))
    .animation(Motion.microIn.staggered(index: index, reduceMotion: reduceMotion), value: appeared)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(title)
    .accessibilityValue(stateWord(state))
  }

  @ViewBuilder
  private func stageSymbol(_ state: RowState) -> some View {
    switch state {
    case .done:
      Image(systemName: "checkmark.circle.fill")
        .font(.title3)
        .foregroundStyle(ThemePalette.accent)
    case .active:
      ProgressView()
        .controlSize(.small)
        .tint(ThemePalette.accent)
    case .pending:
      Image(systemName: "circle")
        .font(.title3)
        .foregroundStyle(ThemePalette.tertiaryText)
    case .blocked:
      Image(systemName: "exclamationmark.circle.fill")
        .font(.title3)
        .foregroundStyle(.red)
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
        .frame(maxWidth: .infinity, minHeight: 44)
    }
    .openCodePrimaryButton()
    .tint(ThemePalette.sendButtonBackground)
    .foregroundStyle(ThemePalette.sendButtonForeground)
    .accessibilityIdentifier(identifier)
  }

  private func secondaryAction(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
    Button {
      actionTapCount += 1
      action()
    } label: {
      Text(title)
        .font(.headline)
        .frame(maxWidth: .infinity, minHeight: 44)
    }
    .openCodeSecondaryButton()
    .accessibilityIdentifier(identifier)
  }

  private var logButton: some View {
    Button {
      showingLog = true
    } label: {
      Text("Log")
        .font(.headline)
        .frame(maxWidth: .infinity, minHeight: 44)
    }
    .openCodeSecondaryButton()
    .accessibilityIdentifier("startup-log")
  }

  // MARK: - Log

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
