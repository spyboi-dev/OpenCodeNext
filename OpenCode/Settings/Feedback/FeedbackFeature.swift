import ComposableArchitecture
import Foundation
import Sharing
import SwiftUI

/// Send Feedback (docs/drawer-and-settings.md#send-feedback): a short form
/// that opens a prefilled GitHub issue for this port. Home keeps one, and
/// presents its sheet while `form` is set. Nothing is transmitted until the
/// person submits the issue on GitHub.
@Reducer
struct FeedbackFeature {
  @ObservableState
  struct State: Equatable {
    var form: Form?
  }

  struct Form: Equatable {
    var context: FeedbackContext
    var draft = FeedbackDraft()
    var phase = Phase.composing

    var canSend: Bool { !draft.trimmedMessage.isEmpty && phase != .opening }
  }

  enum Phase: Equatable {
    case composing
    case opening
    case failed(String)
  }

  enum Action: Equatable {
    /// Send Feedback was chosen: the form opens.
    case requested(FeedbackContext)
    case draftChanged(FeedbackDraft)
    case sendTapped
    case openFinished(Bool)
    case cancelTapped
    case dismissed
  }

  nonisolated enum CancelID: Hashable, Sendable { case open }

  @Dependency(\.openURL) var openURL
  @Dependency(\.haptics) var haptics

  var body: some Reducer<State, Action> {
    Reduce { state, action in
      switch action {
      case let .requested(context):
        guard state.form == nil else { return .none }
        state.form = Form(context: context)
        return .none

      case let .draftChanged(draft):
        guard state.form != nil, state.form?.phase != .opening, state.form?.draft != draft else { return .none }
        state.form?.draft = draft
        if case .failed = state.form?.phase { state.form?.phase = .composing }
        return .none

      case .sendTapped:
        guard let form = state.form, form.canSend else { return .none }
        guard let url = FeedbackIssueURL.url(draft: form.draft, context: form.context, environment: .current) else {
          haptics.play(.error)
          state.form?.phase = .failed("Couldn’t open GitHub. Try again.")
          return .none
        }
        haptics.play(.confirm)
        state.form?.phase = .opening
        return .run { [openURL] send in
          await send(.openFinished(await openURL(url)))
        }
        .cancellable(id: CancelID.open, cancelInFlight: true)

      case let .openFinished(opened):
        guard state.form?.phase == .opening else { return .none }
        if opened {
          haptics.play(.success)
          state.form = nil
        } else {
          haptics.play(.error)
          state.form?.phase = .failed("Couldn’t open GitHub. Try again.")
        }
        return .none

      case .cancelTapped, .dismissed:
        guard state.form != nil else { return .none }
        state.form = nil
        return .cancel(id: CancelID.open)
      }
    }
  }
}

extension HomeFeature.State {
  /// Where a session's Send Feedback was chosen.
  var feedbackContext: FeedbackContext {
    let detail = topDetail
    return FeedbackContext(
      screen: detail?.session == nil ? "New Session" : "Session",
      instance: server.friendlyName,
      model: detail?.currentModel.map { "\($0.providerID)/\($0.id)" },
      agent: detail?.session?.agent ?? detail?.sendAgent
    )
  }
}
