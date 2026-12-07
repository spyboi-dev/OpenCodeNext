#!/bin/bash
# Execute the bundled socat under qemu-aarch64 against the
# real fix10 base libraries and prove VSOCK support from
# the binary's own output. Bundle v2's socat had VSOCK all
# along; the device failure was tar modes (2770 dirs)
# locking the guest user out (2026-12-08). This test
# asserts both: the binary runs with WITH_VSOCK 1 and
# VSOCK-LISTEN, and every tar directory is traversable by
# the guest user.
set -e
cd "$(dirname "$0")"
QEMU="${QEMU:-$HOME/workspace/qemu-bin/qemu-aarch64}"
ROOTFS="work/rootfs-slim"
TAR="${1:-bundle-work/tools.tar.xz}"
[ -f "$TAR" ] || { echo "FAIL: $TAR missing"; exit 1; }

python3 - "$TAR" <<'PY'
import tarfile, sys
t = tarfile.open(sys.argv[1])
bad = []
for m in t.getmembers():
    if m.isdir() and (m.mode & 0o005) != 0o005:
        bad.append((m.name, oct(m.mode)))
    if m.name.endswith(('socat/socat', 'socat/socat.bin')) and (m.mode & 0o111) != 0o111:
        bad.append((m.name, oct(m.mode)))
if bad:
    print('FAIL tar modes lock out the guest user:', bad); sys.exit(1)
print('OK tar modes: directories traversable, socat executable')
PY

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
tar -xJf "$TAR" -C "$TMP" tools/socat
BIN="$TMP/tools/socat/socat.bin"
[ -x "$BIN" ] || { echo "FAIL: socat.bin not executable after extract"; exit 1; }

"$QEMU" -L "$ROOTFS" "$BIN" -V > "$TMP/v.txt" 2>&1
grep -q "socat version" "$TMP/v.txt" || { echo "FAIL: socat -V produced no version"; cat "$TMP/v.txt"; exit 1; }
grep -q "WITH_VSOCK 1" "$TMP/v.txt" || { echo "FAIL: WITH_VSOCK missing"; grep -i vsock "$TMP/v.txt"; exit 1; }
"$QEMU" -L "$ROOTFS" "$BIN" -hh > "$TMP/hh.txt" 2>&1
grep -q "VSOCK-LISTEN" "$TMP/hh.txt" || { echo "FAIL: VSOCK-LISTEN missing from -hh"; exit 1; }
echo "OK bundled socat executes under qemu: $(sed -n 2p "$TMP/v.txt" | cut -c1-50) · WITH_VSOCK 1 · VSOCK-LISTEN present"

# VSOCK listen smoke: qemu-user forwards AF_VSOCK to the
# host kernel when it supports it. Best-effort: a host
# without vsock cannot prove this cell, and the -V/-hh
# execution proof above stands either way.
if "$QEMU" -L "$ROOTFS" "$BIN" VSOCK-LISTEN:4099,fork TCP:127.0.0.1:9 > "$TMP/listen.log" 2>&1 &
then
  LPID=$!
  sleep 2
  if kill -0 $LPID 2>/dev/null; then
    echo "OK socat holds a VSOCK-LISTEN socket under qemu"
    kill $LPID 2>/dev/null || true
  else
    echo "NOTE vsock listen smoke not provable on this host: $(head -1 "$TMP/listen.log")"
  fi
fi
