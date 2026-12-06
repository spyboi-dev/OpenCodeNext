#!/bin/bash
# Qemu userland test: run the shipped phase-1 receiver and
# the boot script's receive + network-wait logic with the
# real TermX fix10 aarch64 userland (perl, sha256sum, stat,
# getent, ip) under qemu-aarch64 -L. The host pusher is
# delayed 5 s (the receiver waits), then streams; arrival
# is proven by the guest's own sha256sum.
set -e
cd "$(dirname "$0")"
ROOTFS="$PWD/rootfs"
QEMU="$HOME/workspace/qemu-bin/qemu-aarch64"
GUEST_PATH="$ROOTFS/usr/bin:$ROOTFS/bin:$ROOTFS/usr/sbin:$ROOTFS/sbin"
# binfmt so guest binaries exec guest binaries (bash ->
# perl/sha256sum/...) exactly as on device.
mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
echo ':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:'"$QEMU"':OCF' > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
export QEMU_LD_PREFIX="$ROOTFS"

run_guest() { "$QEMU" -L "$ROOTFS" "$@"; }

echo "== guest perl + IO::Socket::INET =="
run_guest "$ROOTFS/usr/bin/perl" -MIO::Socket::INET -e 'print "perl IO::Socket::INET OK\n"'

# Pusher: connect with retries, stream file, half-close.
cat > pusher.py <<'EOF'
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

echo "== phase1 receiver (guest perl), pusher 5 s late =="
cp ../boot.sh boot.sh.src
H="$(sha256sum boot.sh.src | cut -d' ' -f1)"
rm -f /tmp/boot.sh.new
run_guest "$ROOTFS/usr/bin/perl" -MIO::Socket::INET -e '$s=IO::Socket::INET->new(LocalPort=>14097,Listen=>1,ReuseAddr=>1)or die;$c=$s->accept;open(F,">","/tmp/boot.sh.new")or die;binmode F;while(sysread($c,$b,65536)){syswrite(F,$b)}close F' &
RECV=$!
OC_PUSH_DELAY=5 python3 pusher.py boot.sh.src 14097
for i in $(seq 30); do
  GOT="$(run_guest "$ROOTFS/usr/bin/sha256sum" /tmp/boot.sh.new 2>/dev/null | run_guest "$ROOTFS/usr/bin/cut" -d' ' -f1 || true)"
  [ "$GOT" = "$H" ] && break
  sleep 1
done
wait $RECV
[ "$GOT" = "$H" ] || { echo "FAIL phase1 receiver hash wait (got $GOT want $H)"; exit 1; }
echo "OK phase1 receiver + guest hash wait"
rm -f /tmp/boot.sh.new

echo "== boot script recv_bundle + wait_for_network (guest userland) =="
# Fixture bundle: small tar.xz with a marker file.
mkdir -p bundle-src/tools
echo fixture > bundle-src/tools/marker
tar -cJf tools.tar.xz -C bundle-src tools
BSHA="$(sha256sum tools.tar.xz | cut -d' ' -f1)"
BSIZE="$(stat -c %s tools.tar.xz)"
# Extract recv_bundle + wait_for_network from the shipped script.
sed -n '/^recv_bundle()/,/^}/p' ../boot.sh > funcs.sh
sed -n '/^wait_for_network()/,/^}/p' ../boot.sh >> funcs.sh
cat > recv-driver.sh <<EOF
#!/bin/bash
export PATH="$GUEST_PATH:\$PATH"
OC_TMP_DIR=/tmp/oc-chroot-tmp
OC_RECV_PORT=14098
OC_BUNDLE_SIZE=$BSIZE
OC_BUNDLE_SHA256=$BSHA
OC_RECV_WAIT_TRIES=60
OC_NET_WAIT_SECONDS=30
mkdir -p "\$OC_TMP_DIR"
source funcs.sh
recv_bundle || exit 1
wait_for_network || exit 1
echo DRIVER-OK
EOF
chmod +x recv-driver.sh
OC_PUSH_DELAY=5 python3 pusher.py tools.tar.xz 14098 &
PUSHER=$!
"$ROOTFS/bin/bash" recv-driver.sh > recv-out.txt 2>&1 || { cat recv-out.txt; echo "FAIL recv driver"; exit 1; }
wait $PUSHER
cat recv-out.txt
grep -q "OC-RECV tools.tar.xz 14098" recv-out.txt || { echo "FAIL OC-RECV missing"; exit 1; }
grep -q "Tools bundle received" recv-out.txt || { echo "FAIL bundle received missing"; exit 1; }
grep -q "Network ready" recv-out.txt || { echo "FAIL network ready missing"; exit 1; }
grep -q "DRIVER-OK" recv-out.txt || { echo "FAIL driver ok missing"; exit 1; }
echo "OK boot script receive + network wait in fix10 userland"
echo "ALL CHROOT TESTS PASSED"
