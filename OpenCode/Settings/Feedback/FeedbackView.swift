import ComposableArchitecture
import SwiftUI

extension View {
  /// Presents Send Feedback's sheet over Home, Settings included.
  func feedbackForm(_ store: StoreOf<FeedbackFeature>) -> some View {
    modifier(FeedbackFormModifier(store: store))
  }
}

private struct FeedbackFormModifier: ViewModifier {
  let store: StoreOf<FeedbackFeature>

  func body(content: Content) -> some View {
    content.sheet(
      isPresented: Binding(
        get: { store.form != nil },
        set: { if !$0 { store.send(.dismissed) } }
      )
    ) {
      FeedbackSheet(store: store)
    }
  }
}

struct FeedbackSheet: View {
  let store: StoreOf<FeedbackFeature>
  @Environment(\.accessibilityReduceMotion) private var reducedMotion

  var body: some View {
    NavigationStack {
      Group {
        if let form = store.form {
          fields(form)
        }
      }
      .navigationTitle("Send Feedback")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if let form = store.form {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { store.send(.cancelTapped) }
              .accessibilityIdentifier("feedback-cancel")
          }
          // In the bar, where the keyboard never covers it.
          ToolbarItem(placement: .confirmationAction) {
            if form.phase == .opening {
              ProgressView()
                .accessibilityLabel("Opening GitHub")
                .accessibilityIdentifier("feedback-sending")
            } else {
              Button("Open GitHub") { store.send(.sendTapped) }
                .disabled(!form.canSend)
                .accessibilityIdentifier("feedback-send")
            }
          }
        }
      }
    }
    .screenName("Send Feedback")
    .interactiveDismissDisabled(store.form?.phase == .opening)
    .accessibilityIdentifier("feedback-sheet")
  }

  private func fields(_ form: FeedbackFeature.Form) -> some View {
    let opening = form.phase == .opening
    return ScrollViewReader { proxy in
      Form {
        if case let .failed(message) = form.phase {
          Section {
            Label(message, systemImage: "exclamationmark.triangle.fill")
              .font(.subheadline)
              .accessibilityIdentifier("feedback-error")
          }
          .id(Self.errorID)
        }
        Section {
          Picker("Category", selection: draft(\.category)) {
            ForEach(FeedbackCategory.allCases) { Text($0.title).tag($0) }
          }
          .pickerStyle(.segmented)
          .listRowInsets(EdgeInsets())
          .listRowBackground(Color.clear)
          .accessibilityIdentifier("feedback-category")
        }
        Section {
          TextField("Subject (optional)", text: draft(\.subject))
            .accessibilityIdentifier("feedback-subject")
          TextField("What happened, or what would you like?", text: draft(\.message), axis: .vertical)
            .lineLimit(5...12)
            .accessibilityIdentifier("feedback-message")
        } footer: {
          Text("Open GitHub opens a prefilled issue for OpenCode iOS. Nothing is sent until you submit it there. Attach screenshots on the GitHub page.")
            .accessibilityIdentifier("feedback-footer")
        }
      }
      .disabled(opening)
      .scrollDismissesKeyboard(.interactively)
      // The reason opening failed sits at the top: bring it into view.
      .onChange(of: form.phase.isFailed) { _, failed in
        guard failed else { return }
        withAnimation(Motion.layout.animation(reduceMotion: reducedMotion)) { proxy.scrollTo(Self.errorID, anchor: .top) }
      }
    }
  }

  private static let errorID = "feedback-error"

  private func draft<Value>(_ keyPath: WritableKeyPath<FeedbackDraft, Value>) -> Binding<Value> {
    Binding(
      get: { (store.form?.draft ?? FeedbackDraft())[keyPath: keyPath] },
      set: { value in
        guard var draft = store.form?.draft else { return }
        draft[keyPath: keyPath] = value
        store.send(.draftChanged(draft))
      }
    )
  }
}

extension FeedbackFeature.Phase {
  var isFailed: Bool {
    if case .failed = self { true } else { false }
  }
}
