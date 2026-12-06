#!/bin/bash
# Fixture test for opencode-boot-v2.sh: runs the exact shipped
# script against a scratch tree with a fixture tool bundle
# pushed over TCP by a local pusher (the host endpoint,
# simulated: the app pushes through tx-vsock-bridge to the
# same guest TCP port), stubbed sudo/apt-get/systemctl/
# socat/ss/ip/getent, and asserts the first-boot tool
# install (receive, hash verify, marker, symlinks, units),
# the network wait, the browser recipe (written once, user
# edits kept), the migrations, the service config, the
# serve command, the failure names (damaged bundle, bundle
# never received, no network), and idempotence. Run before
# publishing the t2 release; a failure here fails the
# release.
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
BUNDLE_SIZE="$(stat -c %s "$FIX/tools.tar.xz")"
# A same-size damaged copy: right length, wrong bytes.
cp "$FIX/tools.tar.xz" "$FIX/tools-damaged.tar.xz"
printf 'XXXX' | dd of="$FIX/tools-damaged.tar.xz" bs=1 seek=100 conv=notrunc status=none
export OC_STUB_LOG="$FIX/stub.log"

# Stubs: sudo runs its arguments; curl succeeds for the
# health probe; apt-get/systemctl/socat/ss/ip/getent record
# and succeed. The getent stub fails when OC_STUB_NO_DNS=1
# (the no-network case).
cat > "$FIX/bin/sudo" <<'EOF'
#!/bin/bash
exec "$@"
EOF
cat > "$FIX/bin/curl" <<'EOF'
#!/bin/bash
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
cat > "$FIX/bin/ip" <<'EOF'
#!/bin/bash
echo "default via 10.0.2.2 dev eth0 proto dhcp"
exit 0
EOF
cat > "$FIX/bin/getent" <<'EOF'
#!/bin/bash
if [ "$OC_STUB_NO_DNS" = 1 ]; then exit 2; fi
echo "151.101.2.132 deb.debian.org"
exit 0
EOF
chmod +x "$FIX/bin/"*

# The host pusher: waits (OC_PUSH_DELAY seconds, the retry
# case: the receiver is already listening when the push
# starts late), then connects to the receiver port with
# retries and streams the file, then half-closes.
cat > "$FIX/pusher.py" <<'EOF'
import os, socket, sys, time
path, port = sys.argv[1], int(sys.argv[2])
time.sleep(float(os.environ.get("OC_PUSH_DELAY", "0")))
data = open(path, "rb").read()
deadline = time.time() + 30
while True:
    try:
        s = socket.create_connection(("127.0.0.1", port), timeout=5)
        break
    except OSError:
        if time.time() > deadline:
            sys.exit("pusher: receiver never accepted")
        time.sleep(0.5)
s.sendall(data)
s.shutdown(socket.SHUT_WR)
s.close()
EOF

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
  OC_BUNDLE_SHA256="$BUNDLE_SHA" \
  OC_BUNDLE_SIZE="$BUNDLE_SIZE" \
  OC_RECV_PORT=14098 \
  OC_RECV_WAIT_TRIES="${OC_RECV_WAIT_TRIES:-60}" \
  OC_NET_WAIT_SECONDS="${OC_NET_WAIT_SECONDS:-60}" \
  OPENCODE_SERVER_PASSWORD="fixture-password" \
  PATH="$FIX/bin:$PATH" \
    bash opencode-boot-v2.sh > "$FIX/out.txt" 2>&1
}

fail() { echo "FAIL: $1" >&2; cat "$FIX/out.txt" >&2; exit 1; }

# Case 1: happy path, pusher 5 s late (the receiver waits;
# the push still lands and verifies).
OC_PUSH_DELAY=5 python3 "$FIX/pusher.py" "$FIX/tools.tar.xz" 14098 &
PUSHER=$!
run_boot
wait $PUSHER
sleep 1
OUT="$FIX/out.txt"
grep -q "OC-BOOTSTRAP-START" "$OUT" || fail "bootstrap start marker missing"
grep -q "PROGRESS 15 Installing tools" "$OUT" || fail "install progress missing"
grep -q "OC-RECV tools.tar.xz 14098" "$OUT" || fail "OC-RECV signal missing"
grep -q "PROGRESS 25 Receiving tools" "$OUT" || fail "receive progress missing"
grep -q "Tools bundle received" "$OUT" || fail "bundle received line missing"
grep -q "PROGRESS 35 Verifying tools" "$OUT" || fail "verify progress missing"
grep -q "PROGRESS 50 Extracting tools" "$OUT" || fail "extract progress missing"
grep -q "PROGRESS 60 Waiting for network" "$OUT" || fail "network wait progress missing"
grep -q "Network ready" "$OUT" || fail "network ready line missing"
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

# Case 2: second run: tools skipped, recipe kept, server
# still starts, no push needed. Break the npm link first:
# the boot must repair it even though the marker is present.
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

# Case 3: damaged bundle (right size, wrong bytes) names
# itself and fails the boot; no marker is written.
rm -rf "$FIX/tools" && mkdir -p "$FIX/tools"
python3 "$FIX/pusher.py" "$FIX/tools-damaged.tar.xz" 14098 &
PUSHER=$!
if run_boot; then fail "damaged bundle boot unexpectedly succeeded"; fi
wait $PUSHER
grep -q "ERROR The tools download is damaged" "$OUT" || fail "damaged bundle not named"
[ ! -f "$FIX/tools/.installed-v1" ] || fail "marker written for damaged bundle"

# Case 4: no push at all: the wait names the missing
# delivery instead of hanging (short wait via the test
# override).
if OC_RECV_WAIT_TRIES=6 run_boot; then fail "no-push boot unexpectedly succeeded"; fi
grep -q "ERROR Couldn't download the tools — the guest didn't receive them" "$OUT" || fail "missing delivery not named"

# Case 5: bundle arrives but the guest has no DNS: the
# network wait names it before apt runs.
python3 "$FIX/pusher.py" "$FIX/tools.tar.xz" 14098 &
PUSHER=$!
if OC_STUB_NO_DNS=1 OC_NET_WAIT_SECONDS=4 run_boot; then fail "no-network boot unexpectedly succeeded"; fi
wait $PUSHER
grep -q "ERROR Couldn't download packages — the guest has no network connection" "$OUT" || fail "no-network failure not named"

# Case 6: phase 1 receiver shape: the perl one-liner the
# app types accepts one push, and the hash wait the typed
# lines run accepts only the pinned bytes.
cp opencode-boot-v2.sh "$FIX/boot.sh.src"
H="$(sha256sum "$FIX/boot.sh.src" | cut -d' ' -f1)"
rm -f /tmp/boot.sh.new
perl -MIO::Socket::INET -e '$s=IO::Socket::INET->new(LocalPort=>14097,Listen=>1,ReuseAddr=>1)or die;$c=$s->accept;open(F,">","/tmp/boot.sh.new")or die;binmode F;while(sysread($c,$b,65536)){syswrite(F,$b)}close F' &
python3 "$FIX/pusher.py" "$FIX/boot.sh.src" 14097
for i in $(seq 30); do
  [ "$(sha256sum /tmp/boot.sh.new 2>/dev/null | cut -d' ' -f1)" = "$H" ] && break
  sleep 1
done
[ "$(sha256sum /tmp/boot.sh.new | cut -d' ' -f1)" = "$H" ] || fail "phase1 receiver hash wait failed"
rm -f /tmp/boot.sh.new

echo "OK opencode-boot-v2.sh fixture test (push receive, hash verify, network wait, failure names, idempotent)"
