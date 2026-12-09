import Foundation

/// Send Feedback's GitHub issue prefill (docs/drawer-and-settings.md#send-feedback).
/// The form only builds a URL; nothing leaves the phone until the person
/// submits the issue on GitHub under their own account.
nonisolated enum FeedbackCategory: String, CaseIterable, Identifiable, Sendable {
  case bug, idea, question

  var id: Self { self }

  var title: String {
    switch self {
    case .bug: "Bug"
    case .idea: "Idea"
    case .question: "Question"
    }
  }
}

/// Where the person was when they opened the form. Only `instance`, the
/// server's friendly label, is carried into the issue; the rest stays local.
nonisolated struct FeedbackContext: Equatable, Sendable {
  var screen: String
  var instance: String?
  var model: String?
  var agent: String?
}

/// What the form holds while the person writes.
nonisolated struct FeedbackDraft: Equatable, Sendable {
  var category = FeedbackCategory.bug
  var subject = ""
  var message = ""

  var trimmedSubject: String { subject.trimmingCharacters(in: .whitespacesAndNewlines) }
  var trimmedMessage: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The app version a report came from.
nonisolated struct FeedbackEnvironment: Equatable, Sendable {
  var version: String
  var build: String

  static var current: Self {
    let app = AppVersion.current
    return Self(version: app.version, build: app.build)
  }
}

/// Builds the prefilled GitHub new-issue URL for this port's repository.
nonisolated enum FeedbackIssueURL {
  static let newIssue = URL(string: "https://github.com/spyboi-dev/OpenCodeNext/issues/new")!

  /// The issue title: the subject when one was typed, else the category and
  /// the message's first line.
  static func title(draft: FeedbackDraft) -> String {
    let subject = draft.trimmedSubject
    if !subject.isEmpty { return String(subject.prefix(120)) }
    let firstLine = draft.trimmedMessage.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
    return String("[\(draft.category.title)] \(firstLine)".prefix(120))
  }

  /// The issue body: what the person typed, then the app version and the
  /// server's friendly label. Nothing else is included.
  static func body(draft: FeedbackDraft, context: FeedbackContext, environment: FeedbackEnvironment) -> String {
    var lines = [draft.trimmedMessage, "", "Category: \(draft.category.title)", "App: OpenCode iOS \(environment.version) (\(environment.build))"]
    if let instance = context.instance, !instance.isEmpty {
      lines.append("Server: \(instance)")
    }
    return lines.joined(separator: "\n")
  }

  static func url(draft: FeedbackDraft, context: FeedbackContext, environment: FeedbackEnvironment) -> URL? {
    var components = URLComponents(url: newIssue, resolvingAgainstBaseURL: false)
    components?.queryItems = [
      URLQueryItem(name: "title", value: title(draft: draft)),
      URLQueryItem(name: "body", value: body(draft: draft, context: context, environment: environment)),
    ]
    return components?.url
  }
}
