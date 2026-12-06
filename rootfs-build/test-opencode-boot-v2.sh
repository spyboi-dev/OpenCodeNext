#!/bin/bash
# Fixture test for opencode-boot-v2.sh: runs the exact shipped
# script against a scratch tree with a fixture tool bundle and
# stubbed sudo/curl/apt-get/systemctl/socat/ss, and asserts the
# first-boot tool install (marker, symlinks, units), the
# browser recipe (written once, user edits kept), the
# migrations, the service config, the serve command, and
# idempotence. Run before publishing the t1 release; a failure
# here fails the release.
# SPDX-License-Identifier: GPL-2.0-or-later
set -e
cd "$(dirname "$0")"
bash -n opencode-boot-v2.sh
echo "OK bash -n opencode-boot-v2.sh"

FIX="$(mktemp -d)"
trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/bin" "$FIX/home/termx" "$FIX/root" "$FIX/tools" "$FIX/systemd" "$FIX/tmp"

# Fixture bundle: stub opencode + node that answer --version,
# plus the two vsock units.
mkdir -p "$FIX/bundle/tools/node/bin" "$FIX/bundle/tools/units"
cat > "$FIX/bundle/tools/opencode" <<'EOF'
#!/bin/bash
if [ "$1" = "--version" ]; then echo "opencode v9.9.9-fixture"; exit 0; fi
echo "opencode $*" >> "$OC_STUB_LOG"
echo "HOME=$HOME" >> "$OC_STUB_LOG"
EOF
cat > "$FIX/bundle/tools/node/bin/node" <<'EOF'
#!/bin/bash
echo "v99.0.0-fixture"
EOF
# npm/npx/corepack mirror the real Node layout: relative
# symlinks into ../lib/node_modules, so a boot script that
# links the symlink instead of its target fails here.
mkdir -p "$FIX/bundle/tools/node/lib/node_modules/npm/bin" "$FIX/bundle/tools/node/lib/node_modules/corepack/dist"
cat > "$FIX/bundle/tools/node/lib/node_modules/npm/bin/npm-cli.js" <<'EOF'
#!/bin/bash
echo "npm-fixture"
EOF
cat > "$FIX/bundle/tools/node/lib/node_modules/npm/bin/npx-cli.js" <<'EOF'
#!/bin/bash
echo "npx-fixture"
EOF
cat > "$FIX/bundle/tools/node/lib/node_modules/corepack/dist/corepack.js" <<'EOF'
#!/bin/bash
echo "corepack-fixture"
EOF
chmod +x "$FIX/bundle/tools/node/lib/node_modules/npm/bin/"* "$FIX/bundle/tools/node/lib/node_modules/corepack/dist/"*
ln -s ../lib/node_modules/npm/bin/npm-cli.js "$FIX/bundle/tools/node/bin/npm"
ln -s ../lib/node_modules/npm/bin/npx-cli.js "$FIX/bundle/tools/node/bin/npx"
ln -s ../lib/node_modules/corepack/dist/corepack.js "$FIX/bundle/tools/node/bin/corepack"
chmod +x "$FIX/bundle/tools/opencode" "$FIX/bundle/tools/node/bin/node"
echo "[Service]" > "$FIX/bundle/tools/units/opencode-vsock-proxy.service"
echo "[Service]" > "$FIX/bundle/tools/units/opencode-vsock-proxy-8000.service"
(cd "$FIX/bundle" && tar -cJf "$FIX/tools.tar.xz" tools)
BUNDLE_SHA="$(sha256sum "$FIX/tools.tar.xz" | cut -d' ' -f1)"
export OC_STUB_LOG="$FIX/stub.log"
export OC_FIXTURE_BUNDLE="$FIX/tools.tar.xz"

# Stubs: sudo runs its arguments; curl serves the fixture
# bundle for the bundle URL and succeeds for the health probe;
# apt-get/systemctl/socat/ss record and succeed.
cat > "$FIX/bin/sudo" <<'EOF'
#!/bin/bash
exec "$@"
EOF
cat > "$FIX/bin/curl" <<'EOF'
#!/bin/bash
out=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-o" ]; then out="$a"; fi
  prev="$a"
done
if [ -n "$out" ]; then cp "$OC_FIXTURE_BUNDLE" "$out"; fi
exit 0
EOF
cat > "$FIX/bin/apt-get" <<'EOF'
#!/bin/bash
echo "apt-get $*" >> "$OC_STUB_LOG"
exit 0
EOF
cat > "$FIX/bin/systemctl" <<'EOF'
#!/bin/bash
echo "systemctl $*" >> "$OC_STUB_LOG"
exit 0
EOF
cat > "$FIX/bin/socat" <<'EOF'
#!/bin/bash
echo "VSOCK-LISTEN VSOCK-CONNECT"
exit 0
EOF
cat > "$FIX/bin/ss" <<'EOF'
#!/bin/bash
echo "LISTEN 0 4096 127.0.0.1:4096 0.0.0.0:*"
EOF
cat > "$FIX/bin/sysctl" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$FIX/bin/"*

run_boot() {
  OC_OLD_HOME="$FIX/home/termux" \
  OC_HOME="$FIX/home/termx" \
  OC_ROOT_HOME="$FIX/root" \
  OC_BOOT_LOG="$FIX/boot.log" \
  OC_SERVE_LOG="$FIX/serve.log" \
  OC_TOOLS_DIR="$FIX/tools" \
  OC_BIN_DIR="$FIX/bin" \
  OC_SYSTEMD_DIR="$FIX/systemd" \
  OC_TMP_DIR="$FIX/tmp" \
  OC_BUNDLE_URL="https://fixture.invalid/tools.tar.xz" \
  OC_BUNDLE_SHA256="$BUNDLE_SHA" \
  OPENCODE_SERVER_PASSWORD="fixture-password" \
  PATH="$FIX/bin:$PATH" \
    bash opencode-boot-v2.sh > "$FIX/out.txt" 2>&1
}

fail() { echo "FAIL: $1" >&2; cat "$FIX/out.txt" >&2; exit 1; }

run_boot
sleep 1
OUT="$FIX/out.txt"
grep -q "OC-BOOTSTRAP-START" "$OUT" || fail "bootstrap start marker missing"
grep -q "PROGRESS 15 Installing tools" "$OUT" || fail "install progress missing"
grep -q "PROGRESS 35 Verifying tools" "$OUT" || fail "verify progress missing"
grep -q "PROGRESS 50 Extracting tools" "$OUT" || fail "extract progress missing"
grep -q "PROGRESS 65 Installing packages" "$OUT" || fail "packages progress missing"
grep -q "PROGRESS 80 Checking tools" "$OUT" || fail "check progress missing"
grep -q "Tools installed (bundle v1)" "$OUT" || fail "tools installed line missing"
[ -f "$FIX/tools/.installed-v1" ] || fail "bundle marker missing"
[ -L "$FIX/bin/opencode" ] || fail "opencode symlink missing"
[ -L "$FIX/bin/node" ] || fail "node symlink missing"
[ "$("$FIX/bin/npm")" = "npm-fixture" ] || fail "npm symlink does not resolve to its target"
[ "$("$FIX/bin/npx")" = "npx-fixture" ] || fail "npx symlink does not resolve to its target"
[ "$("$FIX/bin/corepack")" = "corepack-fixture" ] || fail "corepack symlink does not resolve to its target"
[ -f "$FIX/systemd/opencode-vsock-proxy.service" ] || fail "4096 unit not installed"
[ -f "$FIX/systemd/opencode-vsock-proxy-8000.service" ] || fail "8000 unit not installed"
grep -q "apt-get install .*git jq ripgrep socat python3" "$OC_STUB_LOG" || fail "apt packages not installed"
grep -q "systemctl enable --now opencode-vsock-proxy.service opencode-vsock-proxy-8000.service tx-vsock-bridge.service" "$OC_STUB_LOG" || fail "units not enabled"
grep -q "Browser recipe installed (v2)" "$OUT" || fail "browser recipe not installed"
[ -f "$FIX/root/.config/opencode/AGENTS.md" ] || fail "AGENTS.md missing"
grep -q "playwright-core" "$FIX/root/.config/opencode/AGENTS.md" || fail "AGENTS.md lacks recipe"
grep -q "PROGRESS 90 Starting server" "$OUT" || fail "progress 90 missing"
grep -q "^server listening$" "$OUT" || fail "server listening marker missing"
grep -q "opencode serve --service --port 4096 --hostname 127.0.0.1" "$OC_STUB_LOG" || fail "serve command not assembled"

# Second run: tools skipped, recipe kept, server still starts.
# Break the npm link first: the boot must repair it even
# though the bundle marker is present.
ln -sf /nonexistent/npm "$FIX/bin/npm"
echo "user edit" >> "$FIX/root/.config/opencode/AGENTS.md"
: > "$OC_STUB_LOG"
run_boot
grep -q "Tools already installed (bundle v1)" "$OUT" || fail "second run did not skip tool install"
[ "$("$FIX/bin/npm")" = "npm-fixture" ] || fail "second run did not repair the npm link"
grep -q "Browser recipe already installed (v2)" "$OUT" || fail "second run recipe not idempotent"
grep -q "user edit" "$FIX/root/.config/opencode/AGENTS.md" || fail "user AGENTS.md edit clobbered"
if grep -q "apt-get install" "$OC_STUB_LOG"; then fail "second run re-ran apt install"; fi
grep -q "^server listening$" "$OUT" || fail "second run did not reach listening"

# User AGENTS.md without our marker is left untouched.
rm "$FIX/root/.config/opencode/AGENTS.md"
echo "mine" > "$FIX/root/.config/opencode/AGENTS.md"
run_boot
grep -q "leaving it untouched" "$OUT" || fail "unmarked user AGENTS.md not respected"
grep -q "^mine$" "$FIX/root/.config/opencode/AGENTS.md" || fail "unmarked user AGENTS.md overwritten"

echo "OK opencode-boot-v2.sh fixture test (tool install, recipe, markers, idempotent)"
