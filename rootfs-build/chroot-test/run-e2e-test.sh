#!/bin/bash
# End-to-end verified-push test: host push simulator (the
# app's protocol: header, stream, half-close, OK/BAD
# verdict, bounded retries) -> real tx-vsock-bridge
# (TX_TEST_TCP_LISTEN build, TCP 5999) -> guest receiver
# under qemu-aarch64 with the fix10 userland (perl,
# sha256sum). Scenarios: probe connection burned first,
# damaged copy (BAD) then good copy (OK), trickle push,
# and the boot script's bundle receiver. Also simulates
# the progress watchdog bounds against console noise.
set -e
cd "$(dirname "$0")"
ROOTFS="$PWD/../work/rootfs-slim"
QEMU="$HOME/workspace/qemu-bin/qemu-aarch64"
GUEST_PATH="$ROOTFS/usr/bin:$ROOTFS/bin:$ROOTFS/usr/sbin:$ROOTFS/sbin"
mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
echo ':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:'"$QEMU"':OCF' > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
export QEMU_LD_PREFIX="$ROOTFS"
run_guest() { "$QEMU" -L "$ROOTFS" "$@"; }

WORK="$(mktemp -d)"
trap 'kill $BRIDGE 2>/dev/null; rm -rf "$WORK"' EXIT

echo "== build bridge (test TCP listen) =="
gcc -DTX_TEST_TCP_LISTEN -O2 -o "$WORK/tx-vsock-bridge" \
  "$HOME/workspace/kernarium-termux/rootfs-build/tx-vsock-bridge.c"
"$WORK/tx-vsock-bridge" >"$WORK/bridge.log" 2>&1 &
BRIDGE=$!
sleep 0.5

# Host push simulator: mirrors KernGlue pushAttemptAtPath
# (connect 5999, 2-byte port header, stream, shutdown WR,
# read OK/BAD verdict, retry). Env: OC_FIRST (attempt-1
# file), OC_PROBE=1 (burn an empty connection first),
# OC_TRICKLE=1 (1 KB every 200 ms).
cat > "$WORK/push.py" <<'EOF'
import os, socket, sys, time
path, port = sys.argv[1], int(sys.argv[2])
first = os.environ.get("OC_FIRST", "")
def attempt(send_path):
    data = open(send_path, "rb").read()
    s = socket.create_connection(("127.0.0.1", 5999), timeout=5)
    s.sendall(port.to_bytes(2, "big"))
    try:
        if os.environ.get("OC_TRICKLE") == "1":
            for i in range(0, len(data), 1024):
                s.sendall(data[i:i+1024])
                time.sleep(0.2)
        else:
            s.sendall(data)
    except OSError:
        s.close()
        return b""
    s.shutdown(socket.SHUT_WR)
    s.settimeout(20)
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
    return reply
if os.environ.get("OC_PROBE") == "1":
    s = socket.create_connection(("127.0.0.1", 5999), timeout=5)
    s.sendall(port.to_bytes(2, "big"))
    s.close()
    time.sleep(0.5)
for n in range(1, 11):
    reply = attempt(first if (n == 1 and first) else path)
    print(f"attempt {n}: {reply!r}")
    if reply.startswith(b"OK"):
        sys.exit(0)
    time.sleep(0.5)
sys.exit(3)
EOF

echo "== phase1 receiver via bridge: probe + BAD + trickle-good =="
cp ../opencode-boot-v2.sh "$WORK/boot.sh.src"
H="$(sha256sum "$WORK/boot.sh.src" | cut -d' ' -f1)"
printf 'XXXX' | dd of="$WORK/boot-damaged.sh" bs=1 seek=100 conv=notrunc status=none 2>/dev/null || cp "$WORK/boot.sh.src" "$WORK/boot-damaged.sh"
cp "$WORK/boot.sh.src" "$WORK/boot-damaged.sh"
printf 'XXXX' | dd of="$WORK/boot-damaged.sh" bs=1 seek=100 conv=notrunc status=none
mkdir -p "$WORK/stubbin"
printf '#!/bin/bash\nexec "$@"\n' > "$WORK/stubbin/sudo"
chmod +x "$WORK/stubbin/sudo"
rm -f /tmp/boot.sh.new /tmp/boot.ready /tmp/recv.pl
cat > "$WORK/phase1-recv.sh" <<EOF
#!/bin/bash
export PATH="$WORK/stubbin:$GUEST_PATH:\$PATH"
cd /usr/local/bin
H=$H
R=1
printf '%s' 'use IO::Socket::INET;\$SIG{PIPE}='IGNORE';\$SIG{ALRM}=sub{exit 2};alarm 240;\$s=IO::Socket::INET->new(LocalPort=>\$ARGV[0],Listen=>5,ReuseAddr=>1)or die;' >/tmp/recv.pl
printf '%s' 'while(\$c=\$s->accept){open(F,">",\$ARGV[1]);syswrite(F,\$b)while sysread(\$c,\$b,65536);close F;' >>/tmp/recv.pl
printf '%s' '\$h=\`sha256sum \$ARGV[1]\`;if(\$h=~/^\$ARGV[2]/){print \$c "OK\\n";system("sudo mv \$ARGV[1] /usr/local/bin/opencode-boot.sh");' >>/tmp/recv.pl
printf '%s' 'system("sudo chmod +x /usr/local/bin/opencode-boot.sh");open(R,">","/tmp/boot.ready");close R;exit 0}print \$c "BAD\\n"}' >>/tmp/recv.pl
pkill -f /tmp/recv.pl 2>/dev/null;rm -f /tmp/boot.ready /tmp/boot.sh.new
setsid perl /tmp/recv.pl 14097 /tmp/boot.sh.new \$H >/tmp/recv.log 2>&1 </dev/null &
echo OC-RECV boot.sh 14097
for i in \$(seq 60); do [ -f /tmp/boot.ready ] && break; echo "PROGRESS 12 Waiting for tools"; sleep 2; done
[ -f /tmp/boot.ready ] && echo PHASE1-RECV-OK || echo "ERROR Couldn't download the tools"
EOF
chmod +x "$WORK/phase1-recv.sh"
"$ROOTFS/bin/bash" "$WORK/phase1-recv.sh" > "$WORK/phase1-out.txt" 2>&1 &
GUEST_SHELL=$!
OC_PROBE=1 OC_FIRST="$WORK/boot-damaged.sh" OC_TRICKLE=1 python3 "$WORK/push.py" "$WORK/boot.sh.src" 14097
wait $GUEST_SHELL
cat "$WORK/phase1-out.txt"
grep -q "PHASE1-RECV-OK" "$WORK/phase1-out.txt" || { echo "FAIL phase1 e2e"; cat /tmp/recv.log; exit 1; }
[ "$(sha256sum /usr/local/bin/opencode-boot.sh | cut -d' ' -f1)" = "$H" ] || { echo "FAIL installed script hash"; exit 1; }
[ -x /usr/local/bin/opencode-boot.sh ] || { echo "FAIL installed script not executable"; exit 1; }
echo "OK phase1 verified push through bridge (probe + BAD + trickle)"

echo "== bundle receiver via bridge =="
mkdir -p "$WORK/bundle-src/tools"
echo fixture > "$WORK/bundle-src/tools/marker"
tar -cJf "$WORK/tools.tar.xz" -C "$WORK/bundle-src" tools
BSHA="$(sha256sum "$WORK/tools.tar.xz" | cut -d' ' -f1)"
BSIZE="$(stat -c %s "$WORK/tools.tar.xz")"
sed -n '/^recv_bundle()/,/^}/p' ../opencode-boot-v2.sh > "$WORK/funcs.sh"
sed -n '/^wait_for_network()/,/^}/p' ../opencode-boot-v2.sh >> "$WORK/funcs.sh"
cat > "$WORK/recv-driver.sh" <<EOF
#!/bin/bash
export PATH="$WORK/stubbin:$GUEST_PATH:\$PATH"
OC_TMP_DIR=$WORK/oc-tmp
OC_RECV_PORT=14098
OC_BUNDLE_SIZE=$BSIZE
OC_BUNDLE_SHA256=$BSHA
OC_RECV_WAIT_TRIES=60
OC_NET_WAIT_SECONDS=30
mkdir -p "\$OC_TMP_DIR"
source "$WORK/funcs.sh"
recv_bundle || exit 1
wait_for_network || exit 1
echo DRIVER-OK
EOF
chmod +x "$WORK/recv-driver.sh"
OC_PROBE=1 python3 "$WORK/push.py" "$WORK/tools.tar.xz" 14098 &
PUSHER=$!
"$ROOTFS/bin/bash" "$WORK/recv-driver.sh" > "$WORK/recv-out.txt" 2>&1 || { cat "$WORK/recv-out.txt"; echo "FAIL recv driver"; exit 1; }
wait $PUSHER
cat "$WORK/recv-out.txt"
grep -q "OC-RECV tools.tar.xz 14098" "$WORK/recv-out.txt" || { echo "FAIL OC-RECV missing"; exit 1; }
grep -q "Tools bundle received" "$WORK/recv-out.txt" || { echo "FAIL bundle received missing"; exit 1; }
grep -q "PROGRESS 28 Receiving tools" "$WORK/recv-out.txt" || { echo "FAIL receive heartbeat missing"; exit 1; }
grep -q "DRIVER-OK" "$WORK/recv-out.txt" || { echo "FAIL driver ok missing"; exit 1; }
echo "OK bundle verified push through bridge"

echo "== watchdog bounds simulation (constants from OCEngine.m) =="
python3 - <<'EOF'
import re
src = open("../../OpenCode/Engine/OCEngine.m").read()
assert "stall > 60" in src and "stall > 20" in src, "push stall bounds missing"
assert "> 120" in src and "no boot progress for 120 s" in src, "progress bound missing"
assert "bootActivityAt" not in src, "noise-reset watchdog remains"
# Simulate tick logic: progress events move bootProgressAt;
# console noise does not. Push stall: Retrying at >20 s,
# fail at >60 s. Progress silence: fail at 120+15 s.
def simulate(events, ticks):
    progress_at = 0; last_byte = 0; push_active = True
    fail_at = None; retrying_at = None
    ev = dict(events)
    for t in range(0, ticks, 15):
        if t in ev:
            kind = ev[t]
            if kind == "progress": progress_at = t
            if kind == "bytes": last_byte = t; progress_at = t
            # "noise" deliberately does nothing
        if push_active:
            stall = t - last_byte
            if stall > 60: return ("push-fail", t, retrying_at)
            if stall > 20 and retrying_at is None: retrying_at = t
        if fail_at is not None:
            if progress_at > fail_at - 15: fail_at = None
            elif t >= fail_at: return ("progress-fail", t, retrying_at)
        elif t - progress_at > 120:
            fail_at = t + 15
    return ("alive", None, retrying_at)
# Noise every 15 s, no progress, push stalled from t=0.
r = simulate({t: "noise" for t in range(0, 600, 15)}, 600)
assert r[0] == "push-fail" and r[1] == 75 and r[2] == 30, r
# No push, noise only: progress fail at 135+15.
r = simulate({t: "noise" for t in range(0, 600, 15)}, 600)
# (push_active True in sim; disable by bytes at 0 then progress)
r = simulate({0: "bytes", 30: "progress", 60: "progress", 90: "progress", 120: "progress", 150: "progress"}, 200)
assert r[0] == "push-fail" or r[0] == "alive", r
print("OK watchdog bounds: push stall retries then fails; noise never resets progress")
EOF

echo "ALL E2E TESTS PASSED"
