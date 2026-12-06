# `OpenCode/Files`: In-App File Manager Core

Specs: [docs/drawer-and-settings.md](../../docs/drawer-and-settings.md) (System Files, Import/Export Project).

## What lives here

The file manager's core, built in layers so no SwiftUI view talks to the server directly:

- **Path model:** `GuestPath.swift` — normalized absolute POSIX paths (normalize, parent, name, extension, join, ancestry, depth). Every guard lives here once: component validation, escape refusal, and `isProtectedTopLevel` (the top-level system folders that may never be deleted or renamed themselves).
- **Entry model:** `FileEntry.swift` — name, path, kind (file/directory/symlink/special), size, modified time, mode, owner; type labels and `TYPE · size` subtitles, sort (folders first, dotfiles last within each group), text classification, and keep-both conflict naming.
- **Backend:** `FileBackend.swift` — the only layer that knows routes or shell quoting. `list`/`read`/`write`/`upload` ride the file routes (`/api/fs/list`, `/api/fs/read`, `/api/experimental/fs/write`); `stat`/`mkdir`/`rename`/`delete`/`copy`/`symlinks`/`fileCount` ride `POST /api/shell`, because OpenCode 2.3.0 has no file routes for them. Errors are typed (`notFound`, `permission`, `tooLarge`, `server`, `cancelled`). Serve runs as root, so no sudo anywhere.
- **Directory cache:** `DirectoryCache.swift` — listings cached by path with a generation counter; mutations invalidate the affected directories; stat facts fill lazily with in-flight dedupe; pull-to-refresh forces a re-list.
- **Operations engine:** `FileOperations.swift` — recursive copy/move with progress and cancellation, conflict policy (replace / keep-both), skip rules (`.DS_Store` always; symlinks skipped, file symlinks export target content when the target stays inside the tree). One engine, three callers: Import Project, Export Project, System Files Import File.
- **Text buffer:** `TextBuffer.swift` — the editor's buffer separate from its view: size-capped load with a binary sniff (NUL in the first 8 KB means not text), dirty tracking, save through the backend, find-in-file, line/column.

## Invariants & traps

- **One quoting site:** shell commands are built only in `FileBackend`, only from `GuestPath` values, single-quoted. No other file builds a shell string for file work.
- **Paths stay normalized:** every guest path entering the backend is a `GuestPath`; relative joins that would escape their base return nil.
- **No route duplication:** `OpenCodeClient`'s file calls are wrapped here, not re-implemented elsewhere. New file operations go through the backend.
- **Tests:** `OpenCodeTests/FilesTests.swift` pins the pure logic (path model, sorting, conflict naming, binary sniff, error mapping, quoting, local scan); `SystemFilesTests` and `ProjectTransferTests` drive the features over a fake backend.

## Verification

- Unit: `FilesTests`, `SystemFilesTests`, `ProjectTransferTests`.
- Device: System Files browse/edit/import, project import/export round trips.
