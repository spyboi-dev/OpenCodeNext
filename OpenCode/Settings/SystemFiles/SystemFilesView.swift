import ComposableArchitecture
import SwiftUI

/// Settings › System Files: the whole guest filesystem, opening
/// in the agent folder (`/root/.config/opencode`). Back walks
/// parents to `/`; the path bar and shortcut chips jump.
struct SystemFilesView: View {
  @State private var store: StoreOf<SystemFilesFeature>
  @EnvironmentObject private var engineHost: EngineHost

  init(server: OpenCodeServer) {
    _store = State(initialValue: Store(initialState: SystemFilesFeature.State(server: server)) {
      SystemFilesFeature()
    })
  }

  var body: some View {
    NavigationStack(path: routes) {
      rootContent
        .navigationDestination(for: SystemFilesFeature.Route.self) { route in
          switch route {
          case let .folder(path):
            SystemFolderView(store: store, path: path)
          case let .file(entry):
            SystemFileView(store: store, entry: entry)
          }
        }
    }
    .navigationTitle("System Files")
    .navigationBarTitleDisplayMode(.inline)
    .screenName("Settings › System Files")
    .sheet(item: promptBinding) { prompt in
      NamePromptView(prompt: prompt) { name in
        store.send(.promptSubmitted(name))
      } onCancel: {
        store.send(.promptDismissed)
      }
    }
    .confirmationDialog(
      deleteTitle,
      isPresented: deleteBinding,
      titleVisibility: .visible
    ) {
      Button("Delete", role: .destructive) { store.send(.deleteConfirmed) }
      Button("Cancel", role: .cancel) { store.send(.deleteDismissed) }
    } message: {
      Text(deleteMessage)
    }
    .alert("Something Went Wrong", isPresented: errorBinding) {
      Button("OK") { store.send(.actionErrorDismissed) }
    } message: {
      Text(store.actionError ?? "")
    }
    .sheet(isPresented: sharePresented) {
      if let url = store.shareURL {
        ShareSheet(url: url) { store.send(.shareDismissed) }
      }
    }
    .overlay {
      if let importing = store.importState {
        importOverlay(importing)
      }
    }
  }

  private var routes: Binding<[SystemFilesFeature.Route]> {
    Binding(
      get: { store.routes },
      set: { store.send(.routesChanged($0)) }
    )
  }

  @ViewBuilder private var rootContent: some View {
    if engineHost.phase == .running {
      SystemFolderView(store: store, path: .root)
    } else {
      engineGate
    }
  }

  private var engineGate: some View {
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
  }

  private func importOverlay(_ importing: SystemFilesFeature.State.ImportState) -> some View {
    VStack(spacing: 12) {
      ProgressView(value: Double(importing.done), total: Double(max(importing.total, 1)))
      Text("Importing \(importing.currentName)")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
      Button("Cancel") { store.send(.importCancelled) }
        .openCodeSecondaryButton()
    }
    .padding(20)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    .padding(32)
  }

  private var promptBinding: Binding<SystemFilesFeature.State.Prompt?> {
    Binding(
      get: { store.prompt },
      set: { if $0 == nil { store.send(.promptDismissed) } }
    )
  }

  private var deleteBinding: Binding<Bool> {
    Binding(
      get: { store.deleteTarget != nil },
      set: { if !$0 { store.send(.deleteDismissed) } }
    )
  }

  private var deleteTitle: String {
    guard let target = store.deleteTarget else { return "Delete?" }
    return target.isDirectory ? "Delete Folder?" : "Delete File?"
  }

  private var deleteMessage: String {
    guard let target = store.deleteTarget else { return "" }
    if target.path.rawValue.hasPrefix("/root/.local/share/opencode") {
      return "“\(target.name)” is in Data. Deleting it can remove sessions or sign-ins."
    }
    if !target.path.isUnderHome {
      return "Delete \(target.path.rawValue)? This is outside your home folder and can break the guest system."
    }
    return "“\(target.name)” will be deleted from the guest."
  }

  private var errorBinding: Binding<Bool> {
    Binding(
      get: { store.actionError != nil },
      set: { if !$0 { store.send(.actionErrorDismissed) } }
    )
  }

  private var sharePresented: Binding<Bool> {
    Binding(
      get: { store.shareURL != nil },
      set: { if !$0 { store.send(.shareDismissed) } }
    )
  }
}

extension SystemFilesFeature.State.Prompt: Identifiable {
  var id: String {
    switch self {
    case let .newFolder(parent): "folder:\(parent.rawValue)"
    case let .newFile(parent): "file:\(parent.rawValue)"
    case let .rename(entry): "rename:\(entry.path.rawValue)"
    }
  }

  var title: String {
    switch self {
    case .newFolder: "New Folder"
    case .newFile: "New File"
    case .rename: "Rename"
    }
  }

  var initialName: String {
    switch self {
    case .newFolder, .newFile: ""
    case let .rename(entry): entry.name
    }
  }

  var placeholder: String {
    switch self {
    case .newFolder: "Folder name"
    case .newFile: "File name, like SKILL.md"
    case .rename: "Name"
    }
  }
}

private struct NamePromptView: View {
  var prompt: SystemFilesFeature.State.Prompt
  var onSubmit: (String) -> Void
  var onCancel: () -> Void
  @State private var name = ""
  @FocusState private var focused: Bool

  var body: some View {
    NavigationStack {
      Form {
        TextField(prompt.placeholder, text: $name)
          .focused($focused)
          .autocorrectionDisabled()
          .textInputAutocapitalization(.never)
          .onSubmit { submit() }
      }
      .navigationTitle(prompt.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { onCancel() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(prompt.title == "Rename" ? "Rename" : "Create") { submit() }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .onAppear {
        name = prompt.initialName
        focused = true
      }
    }
    .presentationDetents([.medium])
  }

  private func submit() {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    onSubmit(trimmed)
  }
}

/// One folder: path bar, shortcut chips, then rows. Folder rows
/// carry a circular chevron; file rows carry a type badge,
/// `TYPE · size`, and a ⋮ menu.
private struct SystemFolderView: View {
  let store: StoreOf<SystemFilesFeature>
  var path: GuestPath
  @State private var filter = ""
  @State private var importing = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    List {
      Section {
        pathBar
          .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 4, trailing: 16))
          .listRowSeparator(.hidden)
        shortcutChips
          .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
          .listRowSeparator(.hidden)
      }
      Section {
        parentRow
        switch store.listings[path] {
        case .loaded?:
          ForEach(visibleEntries) { entry in
            row(entry)
          }
        default:
          EmptyView()
        }
      } header: {
        HStack {
          Text("Name")
          Spacer()
          Menu {
            Picker("Sort", selection: sortBinding) {
              Text("Name").tag(FileEntry.Sort.name)
              Text("Date").tag(FileEntry.Sort.date)
            }
          } label: {
            Image(systemName: "arrow.up.arrow.down")
              .font(.footnote.weight(.semibold))
          }
          .accessibilityLabel("Sort")
          .accessibilityIdentifier("system-files-sort")
        }
        .textCase(nil)
      }
    }
    .listStyle(.insetGrouped)
    .overlay { stateOverlay }
    .navigationTitle(path.isRoot ? "Root" : path.name)
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(true)
    .searchable(text: $filter, prompt: "Search")
    .refreshable { store.send(.refreshTapped(path)) }
    .toolbar {
      ToolbarItem(placement: .navigationBarLeading) {
        Button {
          goUp()
        } label: {
          Image(systemName: "chevron.left")
        }
        .accessibilityLabel(path.isRoot ? "Back to Settings" : "Parent Folder")
        .accessibilityIdentifier("system-files-back")
      }
      ToolbarItemGroup(placement: .primaryAction) {
        Button {
          store.send(.refreshTapped(path))
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .accessibilityLabel("Refresh")
        .accessibilityIdentifier("system-files-refresh")
        Menu {
          Button("New Folder", systemImage: "folder.badge.plus") { store.send(.newFolderTapped(path)) }
          Button("New File", systemImage: "doc.badge.plus") { store.send(.newFileTapped(path)) }
          Button("Import File", systemImage: "square.and.arrow.down") { importing = true }
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Folder Actions")
        .accessibilityIdentifier("system-files-folder-actions")
      }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
      if case let .success(urls) = result {
        store.send(.importPicked(folder: path, urls))
      }
    }
    .task { store.send(.folderAppeared(path)) }
  }

  /// Up one level, like `..`; at `/` this leaves System Files.
  private func goUp() {
    if path.isRoot {
      dismiss()
    } else {
      store.send(.jumpTo(path.parent))
    }
  }

  private var parentRow: some View {
    Button {
      goUp()
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "folder.fill")
          .font(.title3)
          .foregroundStyle(.blue)
          .frame(width: 30)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 2) {
          Text("..")
            .foregroundStyle(.primary)
          Text("Parent folder")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        Spacer()
        Image(systemName: "chevron.right")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
          .frame(width: 26, height: 26)
          .background(Color.secondary.opacity(0.12), in: Circle())
          .accessibilityHidden(true)
      }
      .frame(minHeight: 44)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .disabled(path.isRoot)
    .opacity(path.isRoot ? 0.4 : 1)
    .accessibilityIdentifier("system-files-parent")
  }

  private var pathBar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 4) {
        ForEach(Array(SystemFilesFeature.segments(of: path).enumerated()), id: \.offset) { index, segment in
          if index > 0 {
            Image(systemName: "chevron.right")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.tertiary)
              .accessibilityHidden(true)
          }
          Button(segment.title) {
            store.send(.jumpTo(segment.path))
          }
          .font(.footnote.weight(segment.path == path ? .semibold : .regular))
          .foregroundStyle(segment.path == path ? .primary : .secondary)
          .buttonStyle(.plain)
          .accessibilityIdentifier("system-files-segment-\(index)")
        }
      }
    }
    .accessibilityLabel("Path")
    .accessibilityValue(path.rawValue)
  }

  private var shortcutChips: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(SystemFilesFeature.Shortcut.allCases, id: \.self) { shortcut in
          Button(shortcut.title) {
            store.send(.jumpTo(shortcut.path))
          }
          .font(.footnote.weight(.medium))
          .padding(.horizontal, 12)
          .padding(.vertical, 7)
          .background(
            shortcut.path == path ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
            in: Capsule()
          )
          .foregroundStyle(shortcut.path == path ? Color.accentColor : .primary)
          .buttonStyle(.plain)
          .accessibilityIdentifier("system-files-shortcut-\(shortcut.rawValue)")
        }
      }
    }
  }

  private var sortBinding: Binding<FileEntry.Sort> {
    Binding(
      get: { store.sort },
      set: { store.send(.sortChanged($0)) }
    )
  }

  private var visibleEntries: [FileEntry] {
    let entries = store.state.entries(in: path)
    guard !filter.isEmpty else { return entries }
    return entries.filter { $0.name.localizedStandardContains(filter) }
  }

  @ViewBuilder private func row(_ entry: FileEntry) -> some View {
    if entry.isDirectory {
      NavigationLink(value: SystemFilesFeature.Route.folder(entry.path)) {
        folderLabel(entry)
      }
      .contextMenu { menuItems(entry) }
      .swipeActions(edge: .trailing) { swipeItems(entry) }
    } else {
      HStack(spacing: 0) {
        NavigationLink(value: SystemFilesFeature.Route.file(entry)) {
          fileLabel(entry)
        }
        fileMenu(entry)
      }
      .contextMenu { menuItems(entry) }
      .swipeActions(edge: .trailing) { swipeItems(entry) }
    }
  }

  private func folderLabel(_ entry: FileEntry) -> some View {
    HStack(spacing: 12) {
      Image(systemName: "folder.fill")
        .font(.title3)
        .foregroundStyle(.blue)
        .frame(width: 30)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(entry.name)
          .foregroundStyle(.primary)
          .lineLimit(1)
        Text("Folder")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
      Spacer()
      Image(systemName: "chevron.right")
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(width: 26, height: 26)
        .background(Color.secondary.opacity(0.12), in: Circle())
        .accessibilityHidden(true)
    }
    .frame(minHeight: 44)
    .contentShape(.rect)
  }

  private func fileLabel(_ entry: FileEntry) -> some View {
    HStack(spacing: 12) {
      FileTypeIcon(entry: entry)
        .frame(width: 30)
      VStack(alignment: .leading, spacing: 2) {
        Text(entry.name)
          .foregroundStyle(.primary)
          .lineLimit(1)
        Text(fileSubtitle(entry))
          .font(.footnote)
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer()
    }
    .frame(minHeight: 44)
    .contentShape(.rect)
  }

  private func fileSubtitle(_ entry: FileEntry) -> String {
    entry.subtitle
  }

  private func fileMenu(_ entry: FileEntry) -> some View {
    Menu {
      menuItems(entry)
    } label: {
      Image(systemName: "ellipsis")
        .font(.body.weight(.semibold))
        .foregroundStyle(.secondary)
        .frame(width: 36, height: 44)
        .contentShape(.rect)
    }
    .accessibilityLabel("Actions for \(entry.name)")
    .accessibilityIdentifier("system-files-file-menu")
  }

  @ViewBuilder private func menuItems(_ entry: FileEntry) -> some View {
    if !entry.isDirectory {
      Button("Open", systemImage: "doc.text") {
        store.send(.routesChanged(store.routes + [.file(entry)]))
      }
      if entry.looksLikeText {
        Button("Edit", systemImage: "pencil") {
          store.send(.routesChanged(store.routes + [.file(entry)]))
          store.send(.editTapped)
        }
      }
      Button("Share", systemImage: "square.and.arrow.up") { store.send(.shareTapped(entry)) }
    }
    Button("Copy Path", systemImage: "doc.on.doc") { store.send(.copyPathTapped(entry)) }
    Button("Rename", systemImage: "pencil") { store.send(.renameTapped(entry)) }
    Button("Delete", systemImage: "trash", role: .destructive) { store.send(.deleteTapped(entry)) }
  }

  @ViewBuilder private func swipeItems(_ entry: FileEntry) -> some View {
    Button(role: .destructive) {
      store.send(.deleteTapped(entry))
    } label: {
      Label("Delete", systemImage: "trash")
    }
    Button {
      store.send(.renameTapped(entry))
    } label: {
      Label("Rename", systemImage: "pencil")
    }
    .tint(.orange)
    if !entry.isDirectory {
      Button {
        store.send(.shareTapped(entry))
      } label: {
        Label("Share", systemImage: "square.and.arrow.up")
      }
      .tint(.blue)
    }
  }

  @ViewBuilder private var stateOverlay: some View {
    switch store.listings[path] {
    case nil, .loading?:
      ProgressView()
    case let .failed(message)?:
      ContentUnavailableView {
        Label("Couldn’t Load Files", systemImage: "exclamationmark.triangle")
      } description: {
        Text(message)
      } actions: {
        Button("Try Again") { store.send(.refreshTapped(path)) }
          .openCodePrimaryButton()
      }
    case .loaded?:
      if visibleEntries.isEmpty {
        if filter.isEmpty {
          ContentUnavailableView {
            Label("No Files Yet", systemImage: "folder")
          } description: {
            Text("Import a file or create one to get started.")
          } actions: {
            Button("Import File") { importing = true }
              .openCodePrimaryButton()
            Button("New File") { store.send(.newFileTapped(path)) }
              .openCodeSecondaryButton()
          }
        } else {
          ContentUnavailableView.search(text: filter)
        }
      }
    }
  }
}

/// A document glyph with its type badge, like the Muse app's
/// file rows: MD, JSON, TXT, a code extension, an image, a
/// database, or `?` for the unknown.
private struct FileTypeIcon: View {
  var entry: FileEntry

  var body: some View {
    ZStack(alignment: .bottomTrailing) {
      Image(systemName: symbol)
        .font(.title3)
        .foregroundStyle(tint)
      if let badge {
        Text(badge)
          .font(.system(size: 7, weight: .bold))
          .foregroundStyle(.white)
          .padding(.horizontal, 3)
          .padding(.vertical, 1)
          .background(tint, in: RoundedRectangle(cornerRadius: 3))
          .offset(x: 4, y: 3)
      }
    }
    .accessibilityHidden(true)
  }

  private var ext: String {
    (entry.name as NSString).pathExtension.lowercased()
  }

  private var symbol: String {
    switch ext {
    case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg": "photo.fill"
    case "db", "sqlite", "sqlite3", "wal": "cylinder.split.1x2.fill"
    case "json", "jsonc": "curlybraces"
    case "md", "markdown", "txt", "text", "log": "doc.text.fill"
    case "": "doc.fill"
    default: entry.looksLikeText ? "doc.text.fill" : "doc.fill"
    }
  }

  private var badge: String? {
    switch ext {
    case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "db", "sqlite", "sqlite3", "wal": nil
    case "": "?"
    default: entry.typeLabel
    }
  }

  private var tint: Color {
    switch ext {
    case "md", "markdown": .blue
    case "json", "jsonc": .orange
    case "txt", "text", "log": .gray
    case "png", "jpg", "jpeg", "gif", "webp", "heic", "svg": .green
    case "db", "sqlite", "sqlite3", "wal": .purple
    case "": .gray
    default: .indigo
    }
  }
}

/// One file: text viewer with Edit and Save, or a QuickLook
/// preview. Leaving with unsaved changes asks first.
private struct SystemFileView: View {
  let store: StoreOf<SystemFilesFeature>
  var entry: FileEntry
  @State private var confirmingDiscard = false
  @State private var previewURL: URL?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    Group {
      if let file = store.openFile, file.entry.path == entry.path {
        content(file)
      } else {
        ProgressView()
      }
    }
    .navigationTitle(entry.name)
    .navigationBarTitleDisplayMode(.inline)
    .navigationBarBackButtonHidden(store.openFile?.isDirty == true)
    .toolbar {
      if store.openFile?.isDirty == true {
        ToolbarItem(placement: .navigationBarLeading) {
          Button {
            confirmingDiscard = true
          } label: {
            Image(systemName: "chevron.left")
          }
          .accessibilityLabel("Back")
        }
      }
      ToolbarItemGroup(placement: .primaryAction) {
        if let file = store.openFile, file.entry.path == entry.path {
          if file.isEditing {
            Button("Save") { store.send(.saveTapped) }
              .disabled(!file.isDirty || file.isSaving)
              .accessibilityIdentifier("system-files-save")
          } else if file.phase == .text {
            Button("Edit") { store.send(.editTapped) }
              .accessibilityIdentifier("system-files-edit")
          }
          Menu {
            Button("Share", systemImage: "square.and.arrow.up") { store.send(.shareTapped(entry)) }
            Button("Copy Path", systemImage: "doc.on.doc") { store.send(.copyPathTapped(entry)) }
            Button("Rename", systemImage: "pencil") { store.send(.renameTapped(entry)) }
            Button("Delete", systemImage: "trash", role: .destructive) { store.send(.deleteTapped(entry)) }
          } label: {
            Image(systemName: "ellipsis.circle")
          }
          .accessibilityLabel("File Actions")
        }
      }
    }
    .confirmationDialog("Discard Changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
      Button("Discard Changes", role: .destructive) {
        store.send(.fileClosed)
        dismiss()
      }
      Button("Keep Editing", role: .cancel) {}
    } message: {
      Text("“\(entry.name)” has unsaved changes.")
    }
    .quickLookPreview($previewURL)
    .task { store.send(.fileAppeared(entry)) }
    .onDisappear {
      if store.openFile?.isDirty != true {
        store.send(.fileClosed)
      }
    }
  }

  @ViewBuilder private func content(_ file: SystemFilesFeature.OpenFile) -> some View {
    switch file.phase {
    case .loading:
      ProgressView()
    case .text:
      VStack(spacing: 0) {
        if let saveError = file.saveError {
          Text(saveError)
            .font(.footnote)
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        findBar(file)
        if file.isEditing {
          TextEditor(text: Binding(
            get: { file.buffer?.text ?? "" },
            set: { store.send(.draftChanged($0)) }
          ))
          .font(.system(.body, design: .monospaced))
          .autocorrectionDisabled()
          .textInputAutocapitalization(.never)
        } else {
          ScrollView {
            Text((file.buffer?.text ?? "").isEmpty ? "Empty file" : (file.buffer?.text ?? ""))
              .font(.system(.body, design: .monospaced))
              .foregroundStyle((file.buffer?.text ?? "").isEmpty ? .secondary : .primary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .textSelection(.enabled)
              .padding(16)
          }
        }
        if let buffer = file.buffer {
          Text("\(buffer.lineCount) lines\(buffer.currentMatchPosition.map { " · Line \($0.line), Column \($0.column)" } ?? "")")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
      }
    case .preview:
      ContentUnavailableView {
        Label(entry.name, systemImage: "doc")
      } description: {
        Text(previewSubtitle(file))
      } actions: {
        Button("Preview") { previewURL = file.previewURL }
          .openCodePrimaryButton()
        Button("Share") { store.send(.shareTapped(entry)) }
          .openCodeSecondaryButton()
      }
    case let .tooLarge(message):
      ContentUnavailableView {
        Label("Too Large to Preview", systemImage: "doc")
      } description: {
        Text(message)
      } actions: {
        Button("Share") { store.send(.shareTapped(entry)) }
          .openCodePrimaryButton()
      }
    case let .failed(message):
      ContentUnavailableView {
        Label("Couldn’t Open File", systemImage: "exclamationmark.triangle")
      } description: {
        Text(message)
      } actions: {
        Button("Try Again") { store.send(.fileAppeared(entry)) }
          .openCodePrimaryButton()
      }
    }
  }

  private func findBar(_ file: SystemFilesFeature.OpenFile) -> some View {
    HStack(spacing: 8) {
      TextField("Find", text: Binding(
        get: { file.findQuery },
        set: { store.send(.findQueryChanged($0)) }
      ))
      .textFieldStyle(.roundedBorder)
      .autocorrectionDisabled()
      .textInputAutocapitalization(.never)
      .accessibilityIdentifier("system-files-find")
      if let buffer = file.buffer, !buffer.findMatches.isEmpty {
        Text("\((buffer.currentMatch ?? 0) + 1) of \(buffer.findMatches.count)")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      Button {
        store.send(.findPreviousTapped)
      } label: {
        Image(systemName: "chevron.up")
      }
      .accessibilityLabel("Previous Match")
      Button {
        store.send(.findNextTapped)
      } label: {
        Image(systemName: "chevron.down")
      }
      .accessibilityLabel("Next Match")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
  }

  private func previewSubtitle(_ file: SystemFilesFeature.OpenFile) -> String {
    var parts: [String] = []
    if let size = file.entry.size {
      parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
    }
    if let modified = file.entry.modifiedAt {
      parts.append(modified.formatted(date: .abbreviated, time: .shortened))
    }
    return parts.isEmpty ? "Preview this file" : parts.joined(separator: " · ")
  }
}

private struct ShareSheet: UIViewControllerRepresentable {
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
