import SwiftUI

/// The startup gate: shown until the on-phone server answers.
/// Black, teal accent, one card of real boot stages — the same
/// starting window our engine has always shipped, in SwiftUI.
struct EngineStartupView: View {
  @ObservedObject var engine: EngineHost
  @State private var showingLog = false
  @State private var startedAt = Date()

  private let accent = Color(red: 0x2A / 255, green: 0xB3 / 255, blue: 0xA3 / 255)

  var body: some View {
    ZStack {
      Color.black.ignoresSafeArea()
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 8) {
          Circle().fill(accent).frame(width: 10, height: 10)
          Text(statusTitle).font(.headline).foregroundStyle(.white)
          Spacer()
          TimelineView(.periodic(from: startedAt, by: 1)) { context in
            Text(elapsedText(at: context.date))
              .font(.subheadline.monospacedDigit())
              .foregroundStyle(.white.opacity(0.6))
          }
        }
        Spacer().frame(height: 120)
        Text("OpenCode").font(.system(size: 44, weight: .bold)).foregroundStyle(.white)
        ProgressView(value: engine.progress)
          .progressViewStyle(.linear)
          .tint(accent)
          .padding(.top, 12)
        Text(engine.statusText)
          .font(.subheadline)
          .foregroundStyle(.white.opacity(0.6))
          .padding(.top, 8)
        card.padding(.top, 20)
        if case .failed(let reason) = engine.phase {
          Text(reason)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.85))
            .padding(.top, 16)
        }
        Spacer()
        buttons
      }
      .padding(24)
    }
    .sheet(isPresented: $showingLog) {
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

  private var statusTitle: String {
    switch engine.phase {
    case .installing: "Installing"
    case .starting: "Starting"
    case .updateAvailable: "Update available"
    case .running: "Running"
    case .failed: "Couldn't start"
    }
  }

  private func elapsedText(at date: Date) -> String {
    let seconds = max(0, Int(date.timeIntervalSince(startedAt)))
    return String(format: "%d:%02d", seconds / 60, seconds % 60)
  }

  private var card: some View {
    VStack(spacing: 0) {
      row("System image", state: imageState)
      Divider().background(.white.opacity(0.15))
      row("Engine", state: engineState)
      Divider().background(.white.opacity(0.15))
      row("Server", state: serverState)
    }
    .padding(.horizontal, 16)
    .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 16))
  }

  private enum RowState { case pending, active, done, blocked }

  private var imageState: RowState {
    switch engine.phase {
    case .installing: .active
    case .failed: OCEngine.shared().guestImageInstalled() ? .done : .blocked
    default: .done
    }
  }

  private var engineState: RowState {
    switch engine.phase {
    case .installing: .pending
    case .starting, .updateAvailable: .active
    case .running: .done
    case .failed: .blocked
    }
  }

  private var serverState: RowState {
    switch engine.phase {
    case .running: .done
    case .starting: .active
    case .failed: .blocked
    default: .pending
    }
  }

  private func row(_ title: String, state: RowState) -> some View {
    HStack(spacing: 12) {
      switch state {
      case .done:
        Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
      case .active:
        ProgressView().tint(accent)
      case .pending:
        Image(systemName: "circle").foregroundStyle(.white.opacity(0.4))
      case .blocked:
        Image(systemName: "exclamationmark.circle").foregroundStyle(.red)
      }
      Text(title)
        .foregroundStyle(state == .pending ? .white.opacity(0.5) : .white)
      Spacer()
    }
    .frame(height: 48)
  }

  private var buttons: some View {
    VStack(spacing: 10) {
      switch engine.phase {
      case .updateAvailable:
        primaryButton("Update") { engine.updateTapped() }
        secondaryButton("Start") { engine.startAsIsTapped() }
      case .failed:
        primaryButton("Try Again") { engine.retryTapped() }
      case .installing:
        primaryButton("Installing…") {}.disabled(true)
      default:
        EmptyView()
      }
      HStack(spacing: 10) {
        secondaryButton("Log") { showingLog = true }
        secondaryButton("Continue") { engine.continueTapped() }
      }
    }
  }

  private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).frame(maxWidth: .infinity).frame(height: 48)
    }
    .background(Color.white.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
    .foregroundStyle(.white)
  }

  private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).frame(maxWidth: .infinity).frame(height: 48)
    }
    .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
    .foregroundStyle(.white)
  }
}
