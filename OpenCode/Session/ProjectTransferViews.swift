import ComposableArchitecture
import SwiftUI
import UniformTypeIdentifiers

/// Import Project sheet: pick a folder in Files, watch it copy
/// to this iPhone and into OpenCode, then open it.
struct ImportProjectView: View {
  @Bindable var store: StoreOf<ImportProjectFeature>
  @EnvironmentObject private var engineHost: EngineHost
  @State private var picking = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      content
        .navigationTitle("Import Project")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
          }
        }
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
      if case let .success(urls) = result, let url = urls.first {
        store.send(.picked(url))
      }
    }
    .onAppear {
      if store.phase == .picking, engineHost.phase == .running { picking = true }
    }
    .presentationDetents([.medium, .large])
  }

  @ViewBuilder private var content: some View {
    if engineHost.phase != .running {
      ContentUnavailableView {
        Label("Engine Isn’t Running", systemImage: "bolt.horizontal.circle")
      } description: {
        Text(engineHost.statusText)
      } actions: {
        switch engineHost.phase {
        case .updateAvailable:
          Button("Update") { engineHost.updateTapped() }
            .openCodePrimaryButton()
          Button("Start As Is") { engineHost.startAsIsTapped() }
            .openCodeSecondaryButton()
        case .failed:
          Button("Try Again") { engineHost.retryTapped() }
            .openCodePrimaryButton()
        case .installing, .starting:
          ProgressView()
        case .running:
          EmptyView()
        }
      }
    } else {
      switch store.phase {
      case .picking:
        ContentUnavailableView {
          Label("Import a Project", systemImage: "folder.badge.plus")
        } description: {
          Text("Choose a folder in Files. It copies to Files › OpenCode › Projects, then into OpenCode.")
        } actions: {
          Button("Choose Folder…") { picking = true }
            .openCodePrimaryButton()
            .accessibilityIdentifier("import-project-choose")
        }
      case .downloading:
        progressView(title: "Downloading from iCloud…", detail: store.folderName)
      case .scanning:
        progressView(title: "Reading Folder…", detail: store.folderName)
      case .collision:
        ContentUnavailableView {
          Label("Project Already Exists", systemImage: "folder")
        } description: {
          Text("“\(store.folderName)” is already in Projects. Replace it, or keep both?")
        } actions: {
          Button("Replace") { store.send(.collisionChosen(replace: true)) }
            .openCodePrimaryButton()
          Button("Keep Both") { store.send(.collisionChosen(replace: false)) }
            .openCodeSecondaryButton()
        }
      case .sizeWarning:
        ContentUnavailableView {
          Label("Large Project", systemImage: "folder")
        } description: {
          Text("“\(store.folderName)” is \(ByteCountFormatter.string(fromByteCount: store.totalBytes, countStyle: .file)). Import it anyway?")
        } actions: {
          Button("Import Anyway") { store.send(.sizeConfirmed) }
            .openCodePrimaryButton()
          Button("Cancel") { store.send(.cancelTapped) }
            .openCodeSecondaryButton()
        }
      case .copyingPhone:
        progressView(
          title: "Copying to This iPhone",
          detail: "\(store.doneFiles) of \(store.totalFiles) files",
          fraction: store.progress,
          cancellable: true
        )
      case .copyingGuest:
        progressView(
          title: "Copying into OpenCode",
          detail: "\(store.doneFiles) of \(store.totalFiles) files · \(store.currentName)",
          fraction: store.progress,
          cancellable: true
        )
      case .verifying:
        progressView(title: "Checking the Copy…", detail: store.targetName)
      case .done:
        ContentUnavailableView {
          Label("Project Imported", systemImage: "checkmark.circle")
        } description: {
          Text("“\(store.targetName)” is ready. Its files are also in Files › OpenCode › Projects.")
        } actions: {
          Button("Open Project") { store.send(.openTapped) }
            .openCodePrimaryButton()
            .accessibilityIdentifier("import-project-open")
          Button("Done") { dismiss() }
            .openCodeSecondaryButton()
        }
      case .failed:
        ContentUnavailableView {
          Label("Couldn’t Import Project", systemImage: "exclamationmark.triangle")
        } description: {
          Text(store.failure ?? "Something went wrong.")
        } actions: {
          Button("Try Again") { store.send(.retryTapped) }
            .openCodePrimaryButton()
          Button("Cancel") { dismiss() }
            .openCodeSecondaryButton()
        }
      case .cancelled:
        ContentUnavailableView {
          Label("Import Cancelled", systemImage: "folder")
        } description: {
          Text("The partial import was kept at \(ProjectTransfer.guestProjectsRoot)/\(store.targetName) and in Files › OpenCode › Projects.")
        } actions: {
          Button("Done") { dismiss() }
            .openCodePrimaryButton()
        }
      }
    }
  }

  private func progressView(title: String, detail: String, fraction: Double? = nil, cancellable: Bool = false) -> some View {
    VStack(spacing: 16) {
      if let fraction {
        ProgressView(value: fraction)
          .frame(maxWidth: 280)
      } else {
        ProgressView()
      }
      Text(title)
        .font(.headline)
      Text(detail)
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .multilineTextAlignment(.center)
      if cancellable {
        Button("Cancel") { store.send(.cancelTapped) }
          .openCodeSecondaryButton()
      }
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

private struct ProjectShareSheet: UIViewControllerRepresentable {
  var url: URL
  var onDismiss: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIViewController(context: Context) -> UIViewController { UIViewController() }

  func updateUIViewController(_ controller: UIViewController, context: Context) {
    context.coordinator.onDismiss = onDismiss
    guard context.coordinator.presented != url else { return }
    context.coordinator.presented = url
    let activity = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    activity.popoverPresentationController?.sourceView = controller.view
    activity.completionWithItemsHandler = { [coordinator = context.coordinator] _, _, _, _ in
      coordinator.presented = nil
      coordinator.onDismiss()
    }
    DispatchQueue.main.async { controller.present(activity, animated: true) }
  }

  final class Coordinator {
    var presented: URL?
    var onDismiss: () -> Void = {}
  }
}

/// Export Project sheet: copy the guest project back into
/// Files › OpenCode › Projects, then open or share it.
struct ExportProjectView: View {
  @Bindable var store: StoreOf<ExportProjectFeature>
  @Environment(\.dismiss) private var dismiss
  @State private var sharing = false

  var body: some View {
    NavigationStack {
      content
        .navigationTitle("Export Project")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
          }
        }
    }
    .task { store.send(.task) }
    .sheet(isPresented: $sharing) {
      ProjectShareSheet(url: store.phoneCopyURL) { sharing = false }
    }
    .presentationDetents([.medium, .large])
  }

  @ViewBuilder private var content: some View {
    switch store.phase {
    case .checking, .listing:
      progressView(title: "Reading Project…", detail: store.projectName)
    case .confirmReplace:
      ContentUnavailableView {
        Label("Replace the Copy in Files?", systemImage: "folder")
      } description: {
        Text("Files › OpenCode › Projects already has “\(store.projectName)”. Exporting replaces it with the guest’s current files.")
      } actions: {
        Button("Replace") { store.send(.replaceConfirmed) }
          .openCodePrimaryButton()
          .accessibilityIdentifier("export-project-replace")
        Button("Cancel") { dismiss() }
          .openCodeSecondaryButton()
      }
    case .copying:
      progressView(
        title: "Copying to This iPhone",
        detail: "\(store.doneFiles) of \(store.totalFiles) files · \(store.currentName)",
        fraction: store.progress,
        cancellable: true
      )
    case .verifying:
      progressView(title: "Checking the Copy…", detail: store.projectName)
    case .done:
      ContentUnavailableView {
        Label("Project Exported", systemImage: "checkmark.circle")
      } description: {
        Text("“\(store.projectName)” is in Files › OpenCode › Projects. It is a snapshot from now; export again after the agent changes files.")
      } actions: {
        Link(destination: URL(string: "shareddocuments://")!) {
          Text("Open in Files")
        }
        .openCodePrimaryButton()
        .accessibilityIdentifier("export-project-open-files")
        Button("Share") { sharing = true }
          .openCodeSecondaryButton()
          .accessibilityIdentifier("export-project-share")
        Button("Done") { dismiss() }
          .openCodeSecondaryButton()
      }
    case .failed:
      ContentUnavailableView {
        Label("Couldn’t Export Project", systemImage: "exclamationmark.triangle")
      } description: {
        Text(store.failure ?? "Something went wrong.")
      } actions: {
        Button("Try Again") { store.send(.retryTapped) }
          .openCodePrimaryButton()
        Button("Cancel") { dismiss() }
          .openCodeSecondaryButton()
      }
    case .cancelled:
      ContentUnavailableView {
        Label("Export Cancelled", systemImage: "folder")
      } description: {
        Text("The copy in Files was left unchanged.")
      } actions: {
        Button("Done") { dismiss() }
          .openCodePrimaryButton()
      }
    }
  }

  private func progressView(title: String, detail: String, fraction: Double? = nil, cancellable: Bool = false) -> some View {
    VStack(spacing: 16) {
      if let fraction {
        ProgressView(value: fraction)
          .frame(maxWidth: 280)
      } else {
        ProgressView()
      }
      Text(title)
        .font(.headline)
      Text(detail)
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .multilineTextAlignment(.center)
      if cancellable {
        Button("Cancel") { store.send(.cancelTapped) }
          .openCodeSecondaryButton()
      }
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
