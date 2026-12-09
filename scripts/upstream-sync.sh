#!/usr/bin/env bash
# Upstream sync for OpenCodeNext.
#
# Compares UPSTREAM.md against anomalyco/opencode-mobile (dev) and
# the anomalyco/opencode engine releases. When the shells moved,
# applies the upstream diff (ios/ -> repo root, android/ -> android/)
# with our files protected, runs the bootstrap checks, and commits
# the sync. A conflict outside our files aborts the sync and files
# an issue; the release proceeds on current code.
#
# Outputs (GITHUB_OUTPUT): sha (commit to build), changed, proceed.
set -uo pipefail

UPSTREAM_REPO="anomalyco/opencode-mobile"
UPSTREAM_URL="https://github.com/$UPSTREAM_REPO.git"
ENGINE_REPO="anomalyco/opencode"
PROTECTED_PREFIXES=("OpenCode/Engine/" ".github/" "scripts/upstream-sync.sh")
PROTECTED_FILES=("README.md" "OFFICIAL-SHELL.md" "UPSTREAM.md" "AGENTS.md")

out() { echo "$1=$2" >> "${GITHUB_OUTPUT:-/dev/stdout}"; }

recorded_sha=$(grep -oE 'dev @ [0-9a-f]{40}' UPSTREAM.md | awk '{print $3}')
engine_pin=$(grep -oE '\| [0-9]+\.[0-9]+\.[0-9]+ \(' UPSTREAM.md | awk '{print $2}')
echo "recorded upstream: $recorded_sha"
echo "engine pin: $engine_pin"

git remote add upstream "$UPSTREAM_URL" 2>/dev/null || git remote set-url upstream "$UPSTREAM_URL"
git fetch -q upstream dev
upstream_sha=$(git rev-parse FETCH_HEAD)
echo "upstream dev: $upstream_sha"

# --- Engine pin check -------------------------------------------------
latest_tag=$(gh api "repos/$ENGINE_REPO/releases/latest" -q .tag_name 2>/dev/null || echo "")
latest_ver="${latest_tag#v}"
if [ -n "$latest_ver" ] && [ "$latest_ver" != "$engine_pin" ]; then
  newer=$(printf '%s\n%s\n' "$engine_pin" "$latest_ver" | sort -V | tail -1)
  if [ "$newer" = "$latest_ver" ]; then
    title="Engine update available: $latest_ver"
    existing=$(gh issue list --state open --search "in:title \"$title\"" --json number -q '.[0].number' 2>/dev/null || echo "")
    body="Upstream engine $latest_tag is newer than the pinned $engine_pin.

Release: https://github.com/$ENGINE_REPO/releases/tag/$latest_tag

To adopt it:
1. Rebuild the tool bundle with the new engine (rootfs-build/build-tools-bundle.sh in the guest tooling tree).
2. Publish a new boot script release (t9) carrying the new bundle.
3. Update the pins in OpenCode/Engine/OCToolsInstall.m and the CI greps.
4. Update the engine pin in UPSTREAM.md."
    if [ -n "$existing" ]; then
      gh issue edit "$existing" --body "$body" >/dev/null && echo "engine issue #$existing updated"
    else
      gh issue create --title "$title" --body "$body" >/dev/null && echo "engine issue created"
    fi
  fi
fi

# --- Shell sync -------------------------------------------------------
head_sha=$(git rev-parse HEAD)
if [ "$upstream_sha" = "$recorded_sha" ]; then
  echo "upstream unchanged"
  out sha "$head_sha"; out changed false
  if [ "${GITHUB_EVENT_NAME:-}" = "schedule" ]; then out proceed false; else out proceed true; fi
  exit 0
fi

work=$(mktemp -d)
# Upstream diff since the recorded SHA, split by tree.
git diff "$recorded_sha" "$upstream_sha" -- ios > "$work/ios.patch" || true
git diff "$recorded_sha" "$upstream_sha" -- android > "$work/android.patch" || true
# Map ios/ onto the repo root.
sed -i 's|a/ios/|a/|g; s|b/ios/|b/|g' "$work/ios.patch"
cat "$work/ios.patch" "$work/android.patch" > "$work/all.patch"

# Drop hunks for our protected files; ours win without a conflict.
python3 - "$work/all.patch" "$work/filtered.patch" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
prefixes = ("OpenCode/Engine/", ".github/", "scripts/upstream-sync.sh")
files = ("README.md", "OFFICIAL-SHELL.md", "UPSTREAM.md", "AGENTS.md")
def protected(path):
    return path in files or any(path.startswith(p) for p in prefixes)
out, keep = [], True
for line in open(src):
    if line.startswith("diff --git "):
        parts = line.split()
        path = parts[3][2:] if len(parts) > 3 else ""
        keep = not protected(path)
    if keep:
        out.append(line)
open(dst, "w").writelines(out)
PY

if [ ! -s "$work/filtered.patch" ]; then
  echo "upstream changed only protected files; recording SHA"
  sed -i "s/$recorded_sha/$upstream_sha/" UPSTREAM.md
  git add UPSTREAM.md
  git -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    commit -q -m "Sync upstream opencode-mobile ${upstream_sha:0:7} [skip ci]"
  git push -q origin HEAD:main
  out sha "$(git rev-parse HEAD)"; out changed true; out proceed true
  exit 0
fi

if ! git apply --3way --whitespace=nowarn "$work/filtered.patch" 2> "$work/apply.err"; then
  echo "sync conflict; aborting sync"
  cat "$work/apply.err"
  git checkout -- . 2>/dev/null || true
  git clean -fdq 2>/dev/null || true
  conflicted=$(grep -oE 'error: [^:]+' "$work/apply.err" | sed 's/error: //' | sort -u | sed 's/^/- /')
  title="Upstream sync conflict"
  existing=$(gh issue list --state open --search "in:title \"$title\"" --json number -q '.[0].number' 2>/dev/null || echo "")
  body="Syncing anomalyco/opencode-mobile dev ($upstream_sha) onto $recorded_sha conflicted. The release proceeded on current code; no merge was forced.

Conflicted files:
$conflicted

Resolve by merging upstream $upstream_sha manually, then update UPSTREAM.md."
  if [ -n "$existing" ]; then
    gh issue edit "$existing" --body "$body" >/dev/null && echo "conflict issue #$existing updated"
  else
    gh issue create --title "$title" --body "$body" >/dev/null && echo "conflict issue created"
  fi
  out sha "$head_sha"; out changed false; out proceed true
  exit 0
fi

# Verify before committing: bootstrap payloads and core assertions.
if ! python3 scripts/check-engine-bootstrap.py; then
  echo "bootstrap check failed after sync; aborting"
  git checkout -- . 2>/dev/null || true
  git clean -fdq 2>/dev/null || true
  out sha "$head_sha"; out changed false; out proceed true
  exit 0
fi
if grep -R "disableVoice" OpenCode/Engine >/dev/null; then
  echo "disableVoice present after sync; aborting"
  git checkout -- . 2>/dev/null || true
  git clean -fdq 2>/dev/null || true
  out sha "$head_sha"; out changed false; out proceed true
  exit 0
fi

sed -i "s/$recorded_sha/$upstream_sha/" UPSTREAM.md
git add -A
git -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
  commit -q -m "Sync upstream opencode-mobile ${upstream_sha:0:7} [skip ci]"
git push -q origin HEAD:main
echo "synced to $upstream_sha"
out sha "$(git rev-parse HEAD)"; out changed true; out proceed true
