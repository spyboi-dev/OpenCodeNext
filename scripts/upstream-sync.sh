#!/usr/bin/env bash
# Upstream sync for OpenCodeNext.
#
# Compares UPSTREAM.md against the upstream sources:
#   iOS shell     anomalyco/opencode-mobile  dev -> repo root
#   Android shell anomalyco/opencode-android dev -> android/
#   Engine        anomalyco/opencode releases (pin check)
#
# When a shell moved, applies the upstream diff with our files
# protected, runs the bootstrap checks, and commits the sync.
# A conflict outside our files aborts that shell's sync and
# files an issue; the release proceeds on current code.
#
# Engine updates are auto-adopted after verification (standing
# authorization, 2026-12-09): the bundle rebuild and fixture
# verification happen outside CI, so a newer engine files an
# adoption issue here and the pin moves only once the verified
# bundle ships.
#
# Outputs (GITHUB_OUTPUT): sha (commit to build), changed, proceed.
set -uo pipefail

ENGINE_REPO="anomalyco/opencode"

out() { echo "$1=$2" >> "${GITHUB_OUTPUT:-/dev/stdout}"; }

recorded_ios=$(grep -oE 'ios dev @ [0-9a-f]{40}' UPSTREAM.md | awk '{print $4}')
recorded_android=$(grep -oE 'android dev @ [0-9a-f]{40}' UPSTREAM.md | awk '{print $4}')
engine_pin=$(grep -oE '\| [0-9]+\.[0-9]+\.[0-9]+ \(' UPSTREAM.md | awk '{print $2}')
echo "recorded iOS upstream: $recorded_ios"
echo "recorded Android upstream: $recorded_android"
echo "engine pin: $engine_pin"

git remote add upstream-ios "https://github.com/anomalyco/opencode-mobile.git" 2>/dev/null || git remote set-url upstream-ios "https://github.com/anomalyco/opencode-mobile.git"
git remote add upstream-android "https://github.com/anomalyco/opencode-android.git" 2>/dev/null || git remote set-url upstream-android "https://github.com/anomalyco/opencode-android.git"
git fetch -q upstream-ios dev
ios_sha=$(git rev-parse FETCH_HEAD)
git fetch -q upstream-android dev
android_sha=$(git rev-parse FETCH_HEAD)
echo "iOS upstream dev: $ios_sha"
echo "Android upstream dev: $android_sha"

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

Adoption is automatic once verified (standing authorization): rebuild the tool bundle with the new engine, publish a new boot script release, update the pins in OpenCode/Engine/OCToolsInstall.m and the CI greps, run the fixture and serve smoke, rebuild the Android engine asset, then update the pin in UPSTREAM.md and close this issue. Only a failed verification keeps the old pin."
    if [ -n "$existing" ]; then
      gh issue edit "$existing" --body "$body" >/dev/null && echo "engine issue #$existing updated"
    else
      gh issue create --title "$title" --body "$body" >/dev/null && echo "engine issue created"
    fi
  fi
fi

# --- Shell sync -------------------------------------------------------
head_sha=$(git rev-parse HEAD)
changed=false
work=$(mktemp -d)

# Drop hunks for protected paths; ours win without a conflict.
filter_patch() {
  python3 - "$1" "$2" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
prefixes = (
    "OpenCode/Engine/", ".github/", "scripts/upstream-sync.sh",
    "android/app/src/main/kotlin/ai/opencode/app/engine/",
    "android/feature/media/src/main/kotlin/ai/opencode/feature/media/browser/agent/",
    "android/.github/",
)
files = (
    "README.md", "OFFICIAL-SHELL.md", "UPSTREAM.md", "AGENTS.md",
    "android/scripts/fetch-engine.sh", "android/app/build.gradle.kts",
    "android/README.md",
)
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
}

file_conflict() {
  local name="$1" recorded="$2" upstream="$3" err="$4"
  local conflicted title existing body
  conflicted=$(grep -oE 'error: [^:]+' "$err" | sed 's/error: //' | sort -u | sed 's/^/- /')
  title="Upstream sync conflict"
  existing=$(gh issue list --state open --search "in:title \"$title\"" --json number -q '.[0].number' 2>/dev/null || echo "")
  body="Syncing the $name shell upstream ($upstream) onto $recorded conflicted. The release proceeded on current code; no merge was forced.

Conflicted files:
$conflicted

Resolve by merging upstream $upstream manually, then update UPSTREAM.md."
  if [ -n "$existing" ]; then
    gh issue edit "$existing" --body "$body" >/dev/null && echo "conflict issue #$existing updated"
  else
    gh issue create --title "$title" --body "$body" >/dev/null && echo "conflict issue created"
  fi
}

# Returns 0 when the patch applied (or was empty), 1 on conflict.
apply_patch() {
  local name="$1" recorded="$2" upstream="$3" patch="$4"
  filter_patch "$patch" "$work/filtered.patch"
  if [ ! -s "$work/filtered.patch" ]; then
    echo "$name upstream changed only protected files"
    return 0
  fi
  if git apply --3way --whitespace=nowarn "$work/filtered.patch" 2> "$work/apply.err"; then
    echo "$name sync applied"
    return 0
  fi
  echo "$name sync conflict; aborting that sync"
  cat "$work/apply.err"
  git checkout -- . 2>/dev/null || true
  git clean -fdq 2>/dev/null || true
  file_conflict "$name" "$recorded" "$upstream" "$work/apply.err"
  return 1
}

if [ "$ios_sha" != "$recorded_ios" ]; then
  git diff "$recorded_ios" "$ios_sha" -- ios > "$work/ios.patch" || true
  python3 - "$work/ios.patch" <<'PY'
import sys
path = sys.argv[1]
out = []
for line in open(path):
    if line.startswith(("diff --git ", "--- ", "+++ ", "rename from ", "rename to ", "copy from ", "copy to ")):
        line = line.replace("a/ios/", "a/").replace("b/ios/", "b/")
        line = line.replace("from ios/", "from ").replace("to ios/", "to ")
    out.append(line)
open(path, "w").writelines(out)
PY
  if apply_patch "iOS" "$recorded_ios" "$ios_sha" "$work/ios.patch"; then
    sed -i "s/$recorded_ios/$ios_sha/" UPSTREAM.md
    changed=true
  fi
else
  echo "iOS upstream unchanged"
fi

if [ "$android_sha" != "$recorded_android" ]; then
  git diff "$recorded_android" "$android_sha" > "$work/android-raw.patch" || true
  # Prefix paths with android/ in diff headers only.
  python3 - "$work/android-raw.patch" <<'PY'
import sys
path = sys.argv[1]
out = []
for line in open(path):
    if line.startswith("diff --git a/"):
        parts = line.split(" b/", 1)
        line = parts[0].replace("diff --git a/", "diff --git a/android/", 1) + " b/android/" + parts[1]
    elif line.startswith("--- a/"):
        line = "--- a/android/" + line[6:]
    elif line.startswith("+++ b/"):
        line = "+++ b/android/" + line[6:]
    elif line.startswith(("rename from ", "copy from ")):
        line = line.replace("from ", "from android/", 1)
    elif line.startswith(("rename to ", "copy to ")):
        line = line.replace("to ", "to android/", 1)
    out.append(line)
open(path, "w").writelines(out)
PY
  if apply_patch "Android" "$recorded_android" "$android_sha" "$work/android-raw.patch"; then
    sed -i "s/$recorded_android/$android_sha/" UPSTREAM.md
    changed=true
  fi
else
  echo "Android upstream unchanged"
fi

if [ "$changed" != true ]; then
  out sha "$head_sha"; out changed false
  if [ "${GITHUB_EVENT_NAME:-}" = "schedule" ]; then out proceed false; else out proceed true; fi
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

git add -A
git -c user.name="github-actions[bot]" -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
  commit -q -m "Sync upstream shells (iOS ${ios_sha:0:7}, Android ${android_sha:0:7}) [skip ci]"
git push -q origin HEAD:main
echo "synced"
out sha "$(git rev-parse HEAD)"; out changed true; out proceed true
