#!/bin/bash
# Fixture test for opencode-boot.sh: runs the exact shipped
# script against a scratch tree with stubbed sudo/curl/
# opencode/ss, and asserts the migrations, the service
# config, the assembled serve command, and the markers the
# app watches for. Run by build-opencode-image.sh before
# the chroot; a failure here fails the image build.
# SPDX-License-Identifier: GPL-2.0-or-later
set -e
cd "$(dirname "$0")"
bash -n opencode-boot.sh
echo "OK bash -n opencode-boot.sh"

FIX="$(mktemp -d)"
trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/bin" "$FIX/home/termux/oldproj" "$FIX/home/termx/.config/opencode" "$FIX/root"
echo "old file" > "$FIX/home/termux/oldproj/a.txt"
echo '{"theme":"x"}' > "$FIX/home/termx/.config/opencode/opencode.json"
export OC_STUB_LOG="$FIX/stub.log"

# Stubs: sudo runs its arguments; opencode records the
# serve invocation; curl succeeds at once; ss reports the
# port. The real serve binary is not needed to prove the
# script assembles the right command.
cat > "$FIX/bin/sudo" <<'EOF'
#!/bin/bash
exec "$@"
EOF
cat > "$FIX/bin/opencode" <<'EOF'
#!/bin/bash
echo "opencode $*" >> "$OC_STUB_LOG"
echo "HOME=$HOME" >> "$OC_STUB_LOG"
EOF
cat > "$FIX/bin/curl" <<'EOF'
#!/bin/bash
exit 0
EOF
cat > "$FIX/bin/ss" <<'EOF'
#!/bin/bash
echo "LISTEN 0 4096 127.0.0.1:4096 0.0.0.0:*"
EOF
chmod +x "$FIX/bin/"*

OUT="$FIX/out.txt"
OC_OLD_HOME="$FIX/home/termux" \
OC_HOME="$FIX/home/termx" \
OC_ROOT_HOME="$FIX/root" \
OC_BOOT_LOG="$FIX/boot.log" \
OC_SERVE_LOG="$FIX/serve.log" \
OPENCODE_SERVER_PASSWORD="fixture-password" \
PATH="$FIX/bin:$PATH" \
  bash opencode-boot.sh > "$OUT" 2>&1
sleep 1

fail() { echo "FAIL: $1" >&2; cat "$OUT" >&2; exit 1; }

grep -q "OC-BOOTSTRAP-START" "$OUT" || fail "bootstrap start marker missing"
grep -q "Home migration: moved" "$OUT" || fail "home migration did not run"
[ -f "$FIX/home/termx/oldproj/a.txt" ] || fail "old home contents not moved"
[ -L "$FIX/home/termux" ] || fail "old home symlink missing"
grep -q "Config migration: .config/opencode" "$OUT" || fail "config migration did not run"
[ -L "$FIX/home/termx/.config/opencode" ] || fail "config symlink missing"
[ -f "$FIX/root/.config/opencode/opencode.json" ] || fail "config not moved to root"
[ -f "$FIX/root/.config/opencode/service.json" ] || fail "service.json not written"
grep -q '"password":"fixture-password"' "$FIX/root/.config/opencode/service.json" || fail "service.json password wrong"
[ "$(stat -c %a "$FIX/root/.config/opencode/service.json")" = 600 ] || fail "service.json mode not 600"
grep -q "PROGRESS 90 Starting server" "$OUT" || fail "progress marker missing"
grep -q "opencode serve --service --port 4096 --hostname 127.0.0.1" "$OC_STUB_LOG" || fail "serve command not assembled"
grep -q "HOME=$FIX/root" "$OC_STUB_LOG" || fail "serve HOME is not the root home"
grep -q "^server listening$" "$OUT" || fail "server listening marker missing"
grep -q "Server on 4096 confirmed" "$OUT" || fail "port confirmation missing"
grep -q "server listening" "$FIX/boot.log" || fail "boot log missing markers"

# Second run: idempotent — migrations log "nothing to move"
# and the server still starts.
OC_OLD_HOME="$FIX/home/termux" \
OC_HOME="$FIX/home/termx" \
OC_ROOT_HOME="$FIX/root" \
OC_BOOT_LOG="$FIX/boot.log" \
OC_SERVE_LOG="$FIX/serve.log" \
OPENCODE_SERVER_PASSWORD="fixture-password" \
PATH="$FIX/bin:$PATH" \
  bash opencode-boot.sh > "$OUT" 2>&1
grep -q "Home migration: nothing to move" "$OUT" || fail "second run home migration not idempotent"
grep -q "^server listening$" "$OUT" || fail "second run did not reach listening"

echo "OK opencode-boot.sh fixture test (migrations, service.json, serve command, markers, idempotent)"
