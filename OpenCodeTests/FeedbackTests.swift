import ComposableArchitecture
import Foundation
import Testing
@testable import OpenCode

/// Send Feedback (docs/drawer-and-settings.md#send-feedback): the form opens
/// a prefilled GitHub issue; nothing is transmitted by the app.
@MainActor
struct FeedbackTests {
  private let environment = FeedbackEnvironment(version: "1.0", build: "37")
  private let context = FeedbackContext(screen: "Session", instance: "This iPhone", model: "opencode/big-pickle", agent: "build")

  @Test func issueURLCarriesOnlyTheTypedTextVersionAndServerLabel() throws {
    var draft = FeedbackDraft()
    draft.category = .idea
    draft.subject = "  Export chats  "
    draft.message = "Please add export & share.\nIt would help."
    let url = try #require(FeedbackIssueURL.url(draft: draft, context: context, environment: environment))
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })

    #expect(components.scheme == "https")
    #expect(components.host == "github.com")
    #expect(components.path == "/spyboi-dev/opencode-ios/issues/new")
    #expect(items["title"] == "Export chats")
    #expect(items["body"] == "Please add export & share.\nIt would help.\n\nCategory: Idea\nApp: OpenCode iOS 1.0 (37)\nServer: This iPhone")
    #expect(url.absoluteString.contains("export%20%26%20share"))
    #expect(!url.absoluteString.contains("big-pickle"))
    #expect(!url.absoluteString.contains("Session"))
  }

  @Test func issueTitleFallsBackToCategoryAndFirstLine() {
    var draft = FeedbackDraft()
    draft.message = "It froze on launch\nMore detail"
    #expect(FeedbackIssueURL.title(draft: draft) == "[Bug] It froze on launch")
  }

  @Test func theFormOpensGitHubAndDismissesOnSuccess() async {
    let opened = LockIsolated<[URL]>([])
    let played = LockIsolated<[Haptic]>([])
    let store = TestStore(initialState: FeedbackFeature.State()) {
      FeedbackFeature()
    } withDependencies: {
      $0.openURL = OpenURLEffect { url in opened.withValue { $0.append(url) }; return true }
      $0.haptics.play = { haptic in played.withValue { $0.append(haptic) } }
    }

    await store.send(.requested(context)) { $0.form = FeedbackFeature.Form(context: context) }
    let draft = FeedbackDraft(message: "It froze")
    await store.send(.draftChanged(draft)) { $0.form?.draft = draft }
    await store.send(.sendTapped) { $0.form?.phase = .opening }
    await store.receive(\.openFinished) { $0.form = nil }

    #expect(opened.value.count == 1)
    #expect(opened.value.first?.host == "github.com")
    #expect(opened.value.first?.path == "/spyboi-dev/opencode-ios/issues/new")
    #expect(played.value == [.confirm, .success])
  }

  @Test func aFailedOpenKeepsTheFormWithAnError() async {
    let played = LockIsolated<[Haptic]>([])
    let store = TestStore(initialState: FeedbackFeature.State()) {
      FeedbackFeature()
    } withDependencies: {
      $0.openURL = OpenURLEffect { _ in false }
      $0.haptics.play = { haptic in played.withValue { $0.append(haptic) } }
    }

    await store.send(.requested(context)) { $0.form = FeedbackFeature.Form(context: context) }
    let draft = FeedbackDraft(message: "It froze")
    await store.send(.draftChanged(draft)) { $0.form?.draft = draft }
    await store.send(.sendTapped) { $0.form?.phase = .opening }
    await store.receive(\.openFinished) { $0.form?.phase = .failed("Couldn’t open GitHub. Try again.") }
    #expect(played.value == [.confirm, .error])

    await store.send(.cancelTapped) { $0.form = nil }
  }
}
