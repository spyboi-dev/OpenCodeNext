#!/bin/bash
# Fixture test for opencode-boot-v2.sh: runs the exact shipped
# script against a scratch tree with a fixture tool bundle
# pushed over TCP by a local pusher (the host endpoint,
# simulated: the app pushes through tx-vsock-bridge to the
# same guest TCP port), stubbed sudo/apt-get/systemctl/
# ss/ip/getent, and asserts the first-boot tool install
# (receive, hash verify, marker, symlinks, units), the DNS
# stub fix, serve-first ordering (the server listens with
# the network blackholed; apt extras defer and retry on
# the next boot), the browser recipe (written once, user
# edits kept), the migrations, the service config, the
# serve command, the failure names (damaged bundle, bundle
# never received), idempotence, and five consecutive fresh
# boots all reaching listening with extras ready. Run
# before publishing the t5 release; a failure here fails
# the release.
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
# socat rides the bundle (v2) behind a wrapper; the stub
# binary answers -hh with VSOCK-LISTEN like the real one.
mkdir -p "$FIX/bundle/tools/socat/lib"
cat > "$FIX/bundle/tools/socat/socat.bin" <<'EOF'
#!/bin/bash
if [ "$1" = "-V" ]; then
  echo "socat by Gerhard Rieger and contributors"
  echo "socat version 1.8.0.3 on fixture"
  echo "  #define WITH_VSOCK 1"
else
  echo "VSOCK-LISTEN VSOCK-CONNECT"
fi
exit 0
EOF
cat > "$FIX/bundle/tools/socat/socat" <<'EOF'
#!/bin/sh
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
DIR=$(dirname "$SELF")
exec env LD_LIBRARY_PATH="$DIR/lib" "$DIR/socat.bin" "$@"
EOF
echo "fixture-libwrap" > "$FIX/bundle/tools/socat/lib/libwrap.so.0.7.6"
ln -s libwrap.so.0.7.6 "$FIX/bundle/tools/socat/lib/libwrap.so.0"
chmod +x "$FIX/bundle/tools/socat/socat" "$FIX/bundle/tools/socat/socat.bin"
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
# health probe; apt-get/systemctl/ss/ip/getent record
# and succeed. The getent stub fails when OC_STUB_NO_DNS=1
# (the no-network case); the ip stub withholds the lease
# when OC_STUB_NO_LEASE=1. socat comes from the bundle.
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
# Serve-unit state machine: start/restart runs the unit's
# ExecStart (the fixture serve stub logs and exits, like a
# serve that came up), is-active answers from the state file.
STATE="$OC_SYSTEMD_DIR/.serve-active"
case "$1" in
  is-active)
    [ -f "$STATE" ] && exit 0 || exit 3
    ;;
  start|restart)
    if [ "$2" = "opencode-serve.service" ]; then
      EXEC_LINE=$(grep '^ExecStart=' "$OC_SYSTEMD_DIR/opencode-serve.service" | head -1 | cut -d= -f2-)
      [ -n "$EXEC_LINE" ] || exit 1
      eval "$EXEC_LINE" >> "$OC_SERVE_LOG" 2>&1
      touch "$STATE"
    fi
    exit 0
    ;;
  stop)
    rm -f "$STATE"
    exit 0
    ;;
esac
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
case "$*" in
  *"addr show eth0"*)
    if [ "$OC_STUB_NO_LEASE" = 1 ]; then echo "2: eth0: <BROADCAST,MULTICAST,UP> state UP"; exit 0; fi
    echo "    inet 10.0.2.15/24 brd 10.0.2.255 scope global dynamic eth0"
    ;;
  *"route show default"*)
    if [ "$OC_STUB_NO_LEASE" = 1 ]; then exit 0; fi
    echo "default via 10.0.2.2 dev eth0 proto dhcp"
    ;;
  *) echo "ip $*" ;;
esac
exit 0
EOF
cat > "$FIX/bin/getent" <<'EOF'
#!/bin/bash
if [ "$OC_STUB_NO_DNS" = 1 ]; then exit 2; fi
echo "151.101.2.132 deb.debian.org"
exit 0
EOF
cat > "$FIX/bin/networkctl" <<'EOF'
#!/bin/bash
echo "State: routable"
echo "Address: 10.0.2.15"
echo "Gateway: 10.0.2.2"
echo "DNS: 10.0.2.3"
exit 0
EOF
cat > "$FIX/bin/resolvectl" <<'EOF'
#!/bin/bash
echo "Current DNS Server: 10.0.2.3"
echo "DNS Servers: 10.0.2.3"
exit 0
EOF
chmod +x "$FIX/bin/"*

# The base image's broken DNS config, as shipped: a
# static resolv.conf naming the build cell's server.
cat > "$FIX/resolv.conf" <<'EOF'
nameserver 198.19.0.1
EOF
cat > "$FIX/stub-resolv.conf" <<'EOF'
nameserver 127.0.0.53
EOF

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
  OC_RESOLV_CONF="$FIX/resolv.conf" \
  OC_RESOLV_STUB="$FIX/stub-resolv.conf" \
  OC_SELF="$PWD/opencode-boot-v2.sh" \
  OPENCODE_SERVER_PASSWORD="fixture-password" \
  PATH="$FIX/bin:$PATH" \
    bash opencode-boot-v2.sh > "$FIX/out.txt" 2>&1
}

fail() { echo "FAIL: $1" >&2; cat "$FIX/out.txt" >&2; exit 1; }

# The apt extras run in the background after serve is
# listening; poll the boot log for their verdict line.
wait_extras() {
  local i
  for i in $(seq 40); do
    grep -q "APT extras ready\|APT extras deferred\|APT extras already installed" "$FIX/boot.log" 2>/dev/null && return 0
    sleep 0.5
  done
  return 1
}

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
grep -q "PROGRESS 60 Starting vsock proxies" "$OUT" || fail "proxy progress missing"
grep -q "Tools installed (bundle v5)" "$OUT" || fail "tools installed line missing"
[ -f "$FIX/tools/.installed-v5" ] || fail "bundle marker missing"
[ "$(cat "$FIX/tools/.installed-v5")" = "5 $BUNDLE_SHA" ] || fail "bundle marker does not carry version + hash"
[ "$(cat "$FIX/tools/.socat-ok-v5")" = "$BUNDLE_SHA" ] || fail "socat proof cache missing"
for stage in dns receive verify extract chmod socat proxies tools recipe migrations serve-launch listening total; do
  grep -q "TIMING stage=$stage " "$OUT" || fail "TIMING stage $stage missing"
done
grep -q "DNS: resolv.conf now points at the resolved stub" "$OUT" || fail "DNS fix line missing"
[ "$(readlink "$FIX/resolv.conf")" = "$FIX/stub-resolv.conf" ] || fail "resolv.conf not the stub symlink"
[ -L "$FIX/bin/opencode" ] || fail "opencode symlink missing"
[ -L "$FIX/bin/node" ] || fail "node symlink missing"
[ -L "$FIX/bin/socat" ] || fail "socat symlink missing"
"$FIX/bin/socat" -hh | grep -q "VSOCK-LISTEN" || fail "bundle socat does not answer"
grep -q "socat: .*WITH_VSOCK 1 · VSOCK-LISTEN present" "$OUT" || fail "socat VSOCK verification line missing"
# Every fatal ERROR carries its stage tag so the host
# headline names the stage that failed.
if grep -q 'ERROR [^[]' "$OUT"; then fail "untagged ERROR line in boot output"; fi
[ "$("$FIX/bin/npm")" = "npm-fixture" ] || fail "npm symlink does not resolve to its target"
[ "$("$FIX/bin/npx")" = "npx-fixture" ] || fail "npx symlink does not resolve to its target"
[ "$("$FIX/bin/corepack")" = "corepack-fixture" ] || fail "corepack symlink does not resolve to its target"
[ -f "$FIX/systemd/opencode-vsock-proxy.service" ] || fail "4096 unit not installed"
[ -f "$FIX/systemd/opencode-vsock-proxy-8000.service" ] || fail "8000 unit not installed"
grep -q "systemctl enable --now opencode-vsock-proxy.service opencode-vsock-proxy-8000.service tx-vsock-bridge.service" "$OC_STUB_LOG" || fail "units not enabled"
grep -q "Browser recipe installed (v3)" "$OUT" || fail "browser recipe not installed"
[ -f "$FIX/root/.config/opencode/AGENTS.md" ] || fail "AGENTS.md missing"
grep -q "playwright-core" "$FIX/root/.config/opencode/AGENTS.md" || fail "AGENTS.md lacks recipe"
grep -q "PROGRESS 90 Starting server" "$OUT" || fail "progress 90 missing"
grep -q "^server listening$" "$OUT" || fail "server listening marker missing"
grep -q "opencode serve --service --port 4096 --hostname 127.0.0.1" "$OC_STUB_LOG" || fail "serve command not assembled"
# Serve launches through the systemd unit (t8): unit + env
# file written, unit enabled and started, env file private.
[ -f "$FIX/systemd/opencode-serve.service" ] || fail "serve unit not installed"
grep -q "Restart=on-failure" "$FIX/systemd/opencode-serve.service" || fail "serve unit lacks restart policy"
grep -q "WantedBy=multi-user.target" "$FIX/systemd/opencode-serve.service" || fail "serve unit not boot-enabled"
[ -f "$FIX/root/.config/opencode/serve.env" ] || fail "serve env file missing"
[ "$(stat -c %a "$FIX/root/.config/opencode/serve.env")" = "600" ] || fail "serve env file not private"
grep -q "systemctl enable opencode-serve.service" "$OC_STUB_LOG" || fail "serve unit not enabled"
grep -q "systemctl start opencode-serve.service" "$OC_STUB_LOG" || fail "serve unit not started"
# Extras install behind serve: the marker lands and the
# boot log carries the network verdict + diagnostics.
wait_extras || fail "apt extras never reported"
grep -q "APT extras ready" "$FIX/boot.log" || fail "apt extras not ready"
[ -f "$FIX/tools/.apt-ready" ] || fail "apt marker missing"
grep -q "apt-get install .*git jq ripgrep python3" "$OC_STUB_LOG" || fail "apt packages not installed"
grep -q "NETDIAG begin" "$FIX/boot.log" || fail "network diagnostics missing"

# Case 2: second run: tools skipped, recipe kept, server
# still starts, no push needed. Break the npm link first:
# the boot must repair it even though the marker is present.
ln -sf /nonexistent/npm "$FIX/bin/npm"
echo "user edit" >> "$FIX/root/.config/opencode/AGENTS.md"
: > "$OC_STUB_LOG"
: > "$FIX/boot.log"
WARM_T0=$(date +%s%3N)
run_boot
WARM_MS=$(( $(date +%s%3N) - WARM_T0 ))
echo "warm boot fixture time: ${WARM_MS}ms"
[ "$WARM_MS" -lt 5000 ] || fail "warm boot took ${WARM_MS}ms (target under 5000ms)"
grep -q "OC-TOOLS-CURRENT v5" "$OUT" || fail "warm boot did not signal tools current"
if grep -q "OC-RECV" "$OUT"; then fail "warm boot requested a bundle push"; fi
if grep -q "Extracting tools" "$OUT"; then fail "warm boot re-extracted the bundle"; fi
grep -q "socat: WITH_VSOCK 1 · VSOCK-LISTEN present (cached proof" "$OUT" || fail "warm boot did not use the cached socat proof"
grep -q "TIMING stage=listening " "$OUT" || fail "warm boot TIMING lines missing"
# Warm-boot timing assertion: the script's own TIMING total
# (not fixture wall time) stays under 6 s, and the listening
# stage carries a measured delta.
WARM_TOTAL_MS=$(grep -o "TIMING stage=total elapsed=[0-9]*ms" "$OUT" | tail -1 | grep -o "[0-9]*")
[ -n "$WARM_TOTAL_MS" ] || fail "warm boot TIMING total missing"
[ "$WARM_TOTAL_MS" -lt 6000 ] || fail "warm boot script total ${WARM_TOTAL_MS}ms (target under 6000ms)"
grep -q "serve already running (systemd unit" "$OUT" || fail "warm boot did not reuse the boot-started serve"
grep -q "Tools already installed (bundle v5)" "$OUT" || fail "second run did not skip tool install"
grep -q "DNS: resolv.conf already the resolved stub" "$OUT" || fail "second run DNS fix not idempotent"
[ "$("$FIX/bin/npm")" = "npm-fixture" ] || fail "second run did not repair the npm link"
grep -q "Browser recipe already installed (v3)" "$OUT" || fail "second run recipe not idempotent"
grep -q "user edit" "$FIX/root/.config/opencode/AGENTS.md" || fail "user AGENTS.md edit clobbered"
wait_extras || fail "second run extras never reported"
grep -q "APT extras already installed" "$FIX/boot.log" || fail "second run extras not skipped"
if grep -q "apt-get install" "$OC_STUB_LOG"; then fail "second run re-ran apt install"; fi
grep -q "^server listening$" "$OUT" || fail "second run did not reach listening"

# Case 2b: a legacy version-only marker (pre-t7 installs)
# upgrades in place: cheap verification passes, the socat
# proof re-runs once (no cache yet), the marker gains the
# hash, and no bundle push happens.
echo "5" > "$FIX/tools/.installed-v5"
rm -f "$FIX/tools/.socat-ok-v5"
run_boot
grep -q "OC-TOOLS-CURRENT v5" "$OUT" || fail "legacy marker boot did not take the warm path"
if grep -q "OC-RECV" "$OUT"; then fail "legacy marker boot requested a bundle push"; fi
grep -q "socat: socat version 1.8.0.3" "$OUT" || fail "legacy marker boot did not re-run the socat proof"
[ "$(cat "$FIX/tools/.installed-v5")" = "5 $BUNDLE_SHA" ] || fail "legacy marker not upgraded with the hash"
[ "$(cat "$FIX/tools/.socat-ok-v5")" = "$BUNDLE_SHA" ] || fail "socat proof cache not rewritten"
grep -q "^server listening$" "$OUT" || fail "legacy marker boot did not reach listening"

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
grep -q "ERROR \[download\] Couldn't download the tools — the guest didn't receive them" "$OUT" || fail "damaged bundle delivery not named"
[ ! -f "$FIX/tools/.installed-v5" ] || fail "marker written for damaged bundle"

# Case 3b: damaged first, good second: the receiver's
# BAD loop accepts the retry and the boot succeeds.
OC_PUSH_FIRST="$FIX/tools-damaged.tar.xz" python3 "$FIX/pusher.py" "$FIX/tools.tar.xz" 14098 &
PUSHER=$!
run_boot
wait $PUSHER
grep -q "Tools bundle received" "$OUT" || fail "BAD-then-good bundle not received"
[ -f "$FIX/tools/.installed-v5" ] || fail "BAD-then-good marker missing"
grep -q "^server listening$" "$OUT" || fail "BAD-then-good boot did not reach listening"

# Case 4: no push at all: the wait names the missing
# delivery instead of hanging (short wait via the test
# override). Fresh tools dir: case 3b left the marker.
rm -rf "$FIX/tools" && mkdir -p "$FIX/tools"
if OC_RECV_WAIT_TRIES=6 run_boot; then fail "no-push boot unexpectedly succeeded"; fi
grep -q "ERROR \[download\] Couldn't download the tools — the guest didn't receive them" "$OUT" || fail "missing delivery not named"

# Case 5: bundle arrives but the guest has no DNS:
# serve still reaches listening (apt is off the critical
# path), extras defer with diagnostics in the boot log,
# and no ERROR fails the boot.
rm -rf "$FIX/tools" && mkdir -p "$FIX/tools"
python3 "$FIX/pusher.py" "$FIX/tools.tar.xz" 14098 &
PUSHER=$!
OC_STUB_NO_DNS=1 OC_NET_WAIT_SECONDS=6 run_boot
wait $PUSHER
grep -q "^server listening$" "$OUT" || fail "no-DNS boot did not reach listening"
if grep -q "ERROR Couldn't download packages" "$OUT"; then fail "no-DNS boot still fails on apt"; fi
wait_extras || fail "no-DNS extras never reported"
grep -q "APT extras deferred: no guest network yet" "$FIX/boot.log" || fail "no-DNS extras deferral not logged"
grep -q "NETDIAG begin" "$FIX/boot.log" || fail "no-DNS diagnostics missing"
grep -q "lease=1 route=1 dns=0" "$FIX/boot.log" || fail "no-DNS heartbeat does not name the missing leg"
[ ! -f "$FIX/tools/.apt-ready" ] || fail "apt marker written without network"

# Case 5b: next boot with DNS back: extras retry and
# land, serve still listening. The offline second boot
# shape: tools marker present, only extras outstanding.
: > "$FIX/boot.log"
run_boot
grep -q "^server listening$" "$OUT" || fail "retry boot did not reach listening"
wait_extras || fail "retry extras never reported"
grep -q "APT extras ready" "$FIX/boot.log" || fail "retry extras not ready"
[ -f "$FIX/tools/.apt-ready" ] || fail "retry apt marker missing"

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
# boot log exists. Marker present (case 5b installed
# it), bin dir a regular file: linking the tools must
# fail by name.
[ -f "$FIX/tools/.installed-v5" ] || fail "case 7 setup has no marker"
touch "$FIX/binfile"
if OC_BIN_DIR="$FIX/binfile" run_boot; then fail "broken-link boot unexpectedly succeeded"; fi
grep -q "OC-BOOTSTRAP-START" "$OUT" || fail "start marker missing on broken boot"
grep -q "ERROR \[tools\] Couldn't link the tools" "$OUT" || fail "link failure not named"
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

# Case 8b: serve killed in-guest (the screen-off/on
# recovery case): the boot script relaunches serve through
# the unit without any guest restart — the unit starts
# again and listening is reached.
rm -f "$FIX/systemd/.serve-active"
: > "$OC_STUB_LOG"
run_boot
grep -q "systemctl start opencode-serve.service" "$OC_STUB_LOG" || fail "serve-killed boot did not relaunch serve via unit"
grep -q "^server listening$" "$OUT" || fail "serve-killed boot did not reach listening"
grep -q "opencode serve --service --port 4096" "$OC_STUB_LOG" || fail "serve-killed boot serve command missing"

# Case 9: five consecutive fresh boots (fresh tools,
# homes, and DNS config each time) all reach listening
# with extras ready. One success is not proof.
for n in 1 2 3 4 5; do
  rm -rf "$FIX/tools" "$FIX/home" "$FIX/root" "$FIX/systemd" "$FIX/tmp"
  mkdir -p "$FIX/tools" "$FIX/home/termx" "$FIX/root" "$FIX/systemd" "$FIX/tmp"
  printf 'nameserver 198.19.0.1\n' > "$FIX/resolv.conf"
  rm -f "$FIX/bin/opencode" "$FIX/bin/node" "$FIX/bin/socat" "$FIX/bin/npm" "$FIX/bin/npx" "$FIX/bin/corepack"
  python3 "$FIX/pusher.py" "$FIX/tools.tar.xz" 14098 &
  PUSHER=$!
  run_boot
  wait $PUSHER
  grep -q "^server listening$" "$OUT" || fail "fresh boot $n did not reach listening"
  wait_extras || fail "fresh boot $n extras never reported"
  grep -q "APT extras ready" "$FIX/boot.log" || fail "fresh boot $n extras not ready"
  [ "$(readlink "$FIX/resolv.conf")" = "$FIX/stub-resolv.conf" ] || fail "fresh boot $n DNS fix missing"
  echo "fresh boot $n OK"
done

echo "OK opencode-boot-v2.sh fixture test (verified push, probe/BAD survival, size-known verdict, hash verify, DNS stub fix, serve-first with background extras, failure names, never silent, idempotent, five fresh boots)"
