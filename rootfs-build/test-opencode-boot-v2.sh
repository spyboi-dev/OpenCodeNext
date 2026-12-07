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

# The host pusher: implements the app's verified push
# protocol — connect, stream, half-close, read the
# receiver's verdict, retry until OK (bounded). Options:
# OC_PUSH_DELAY (start late), OC_PUSH_PROBE=1 (burn one
# empty connection first: the receiver must survive it),
# OC_PUSH_FIRST (a different file for attempt 1: the
# BAD-then-good case), OC_PUSH_ATTEMPTS (give up after N).
cat > "$FIX/pusher.py" <<'EOF'
import os, socket, sys, time
path, port = sys.argv[1], int(sys.argv[2])
time.sleep(float(os.environ.get("OC_PUSH_DELAY", "0")))
attempts = int(os.environ.get("OC_PUSH_ATTEMPTS", "10"))
first = os.environ.get("OC_PUSH_FIRST", "")
deadline = time.time() + 60
if os.environ.get("OC_PUSH_PROBE") == "1":
    while True:
        try:
            s = socket.create_connection(("127.0.0.1", port), timeout=5)
            s.close()
            break
        except OSError:
            if time.time() > deadline:
                sys.exit("pusher: probe never connected")
            time.sleep(0.5)
for attempt in range(1, attempts + 1):
    send_path = first if (attempt == 1 and first) else path
    data = open(send_path, "rb").read()
    try:
        s = socket.create_connection(("127.0.0.1", port), timeout=5)
    except OSError:
        time.sleep(0.5)
        continue
    s.sendall(data)
    if os.environ.get("OC_PUSH_NO_EOF") != "1":
        s.shutdown(socket.SHUT_WR)
    s.settimeout(10)
    reply = b""
    try:
        while b"OK" not in reply and b"BAD" not in reply:
            chunk = s.recv(256)
            if not chunk:
                break
            reply += chunk
    except OSError:
        pass
    s.close()
    if reply.startswith(b"OK"):
        sys.exit(0)
    time.sleep(0.5)
sys.exit(3)
EOF

run_boot() {
  OC_OLD_HOME="$FIX/home/termux" \
  OC_HOME="$FIX/home/termx" \
  OC_ROOT_HOME="$FIX/root" \
  OC_BOOT_LOG="$FIX/boot.log" \
  OC_SERVE_LOG="$FIX/serve.log" \
  OC_TOOLS_DIR="$FIX/tools" \
  OC_BIN_DIR="${OC_BIN_DIR:-$FIX/bin}" \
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

# Case 1: happy path, pusher 5 s late and one empty probe
# connection first (the receiver's accept loop must
# survive the probe; the push still lands and verifies).
OC_PUSH_DELAY=5 OC_PUSH_PROBE=1 python3 "$FIX/pusher.py" "$FIX/tools.tar.xz" 14098 &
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

# Case 3: damaged bundle only: the receiver replies BAD
# to every attempt, the pusher gives up, and the boot
# names the missing delivery; no marker is written.
rm -rf "$FIX/tools" && mkdir -p "$FIX/tools"
OC_PUSH_ATTEMPTS=3 python3 "$FIX/pusher.py" "$FIX/tools-damaged.tar.xz" 14098 &
PUSHER=$!
if run_boot; then fail "damaged bundle boot unexpectedly succeeded"; fi
wait $PUSHER || true
grep -q "ERROR Couldn't download the tools — the guest didn't receive them" "$OUT" || fail "damaged bundle delivery not named"
[ ! -f "$FIX/tools/.installed-v1" ] || fail "marker written for damaged bundle"

# Case 3b: damaged first, good second: the receiver's
# BAD loop accepts the retry and the boot succeeds.
OC_PUSH_FIRST="$FIX/tools-damaged.tar.xz" python3 "$FIX/pusher.py" "$FIX/tools.tar.xz" 14098 &
PUSHER=$!
run_boot
wait $PUSHER
grep -q "Tools bundle received" "$OUT" || fail "BAD-then-good bundle not received"
[ -f "$FIX/tools/.installed-v1" ] || fail "BAD-then-good marker missing"
grep -q "^server listening$" "$OUT" || fail "BAD-then-good boot did not reach listening"

# Case 4: no push at all: the wait names the missing
# delivery instead of hanging (short wait via the test
# override). Fresh tools dir: case 3b left the marker.
rm -rf "$FIX/tools" && mkdir -p "$FIX/tools"
if OC_RECV_WAIT_TRIES=6 run_boot; then fail "no-push boot unexpectedly succeeded"; fi
grep -q "ERROR Couldn't download the tools — the guest didn't receive them" "$OUT" || fail "missing delivery not named"

# Case 5: bundle arrives but the guest has no DNS: the
# network wait names it before apt runs.
rm -rf "$FIX/tools" && mkdir -p "$FIX/tools"
python3 "$FIX/pusher.py" "$FIX/tools.tar.xz" 14098 &
PUSHER=$!
if OC_STUB_NO_DNS=1 OC_NET_WAIT_SECONDS=4 run_boot; then fail "no-network boot unexpectedly succeeded"; fi
wait $PUSHER
grep -q "ERROR Couldn't download packages — the guest has no network connection" "$OUT" || fail "no-network failure not named"

# Case 6: phase 1 receiver shape: the recv.pl the app
# writes signals readiness after listen(), accepts in a
# loop, reads exactly the expected byte count (the
# verdict never waits for EOF: the pusher keeps the
# socket open), survives an empty probe connection,
# replies BAD to a damaged copy and OK to the pinned
# bytes, and installs the script itself on OK.
cp opencode-boot-v2.sh "$FIX/boot.sh.src"
H="$(sha256sum "$FIX/boot.sh.src" | cut -d' ' -f1)"
S="$(stat -c %s "$FIX/boot.sh.src")"
mkdir -p "$FIX/p1bin"
rm -f /tmp/boot.sh.new /tmp/boot.ready /tmp/recv.ready
printf '%s' 'use IO::Socket::INET;$SIG{PIPE}='IGNORE';$SIG{ALRM}=sub{exit 2};alarm 240;$s=IO::Socket::INET->new(LocalPort=>$ARGV[0],Listen=>5,ReuseAddr=>1)or die;open(R,">","/tmp/recv.ready");close R;' >/tmp/recv.pl
printf '%s' 'while($c=$s->accept){open(F,">",$ARGV[1]);$g=0;while($g<$ARGV[3]){$n=sysread($c,$b,65536);last if !$n;syswrite(F,$b);$g+=$n}close F;' >>/tmp/recv.pl
printf '%s' '$h=`sha256sum $ARGV[1]`;if($g==$ARGV[3]&&$h=~/^$ARGV[2]/&&system("sudo install -m 0755 $ARGV[1] /usr/local/bin/opencode-boot.sh")==0){print $c "OK\n";close $c;' >>/tmp/recv.pl
printf '%s' 'open(R,">","/tmp/boot.ready");close R;exit 0}print $c "BAD\n";close $c}' >>/tmp/recv.pl
perl -c /tmp/recv.pl >/dev/null || fail "phase1 recv.pl does not compile"
PATH="$FIX/bin:$PATH" setsid perl /tmp/recv.pl 14097 /tmp/boot.sh.new "$H" "$S" >/tmp/recv.log 2>&1 </dev/null &
for i in $(seq 25); do
  [ -f /tmp/recv.ready ] && break
  sleep 0.2
done
[ -f /tmp/recv.ready ] || fail "phase1 receiver never signalled readiness"
OC_PUSH_PROBE=1 OC_PUSH_NO_EOF=1 OC_PUSH_FIRST="$FIX/tools-damaged.tar.xz" python3 "$FIX/pusher.py" "$FIX/boot.sh.src" 14097 || fail "phase1 push never got OK"
for i in $(seq 30); do
  [ -f /tmp/boot.ready ] && break
  sleep 1
done
[ -f /tmp/boot.ready ] || fail "phase1 receiver did not install the script"
[ "$(sha256sum /usr/local/bin/opencode-boot.sh | cut -d' ' -f1)" = "$H" ] || fail "phase1 installed script hash mismatch"
[ -x /usr/local/bin/opencode-boot.sh ] || fail "phase1 installed script not executable"
rm -f /tmp/boot.sh.new /tmp/boot.ready /tmp/recv.ready /tmp/recv.pl

# Case 7: never silent. A broken step names itself on
# the console, the start marker is printed, and the
# boot log exists. Marker present, bin dir a regular
# file: linking the tools must fail by name. Case 5
# left no marker, so install first.
python3 "$FIX/pusher.py" "$FIX/tools.tar.xz" 14098 &
PUSHER=$!
run_boot
wait $PUSHER
[ -f "$FIX/tools/.installed-v1" ] || fail "case 7 setup install left no marker"
touch "$FIX/binfile"
if OC_BIN_DIR="$FIX/binfile" run_boot; then fail "broken-link boot unexpectedly succeeded"; fi
grep -q "OC-BOOTSTRAP-START" "$OUT" || fail "start marker missing on broken boot"
grep -q "ERROR Couldn't link the tools" "$OUT" || fail "link failure not named"
[ -f "$FIX/boot.log" ] || fail "boot log missing on broken boot"

# Case 8: the EXIT trap names a failure the explicit
# checks miss: tee stubbed to fail, so the final
# pipeline breaks; the script must still print an
# ERROR line and leave a boot log behind.
cat > "$FIX/bin/tee" <<'EOF'
#!/bin/bash
exit 1
EOF
chmod +x "$FIX/bin/tee"
if run_boot; then fail "tee-broken boot unexpectedly succeeded"; fi
grep -q "OC-BOOTSTRAP-START" "$OUT" || fail "start marker missing on tee-broken boot"
grep -q "ERROR " "$OUT" || fail "tee-broken boot printed no ERROR"
[ -f "$FIX/boot.log" ] || fail "boot log missing on tee-broken boot"
rm -f "$FIX/bin/tee"

echo "OK opencode-boot-v2.sh fixture test (verified push, probe/BAD survival, size-known verdict, hash verify, network wait, failure names, never silent, idempotent)"
