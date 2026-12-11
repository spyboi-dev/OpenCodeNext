#!/bin/bash
# Build the first-boot tool bundle (release t10): OpenCode
# 2.5.1 + Node 22 + socat + the vsock proxy units, as
# tools.tar.xz. The base image is the plain TermX slim
# fix10; the boot script (opencode-boot-v2.sh, published
# as boot.sh on t10) installs this bundle into the guest
# overlay on first boot. The app downloads both files
# host-side and pushes them to the guest; t1-t4 stay
# published untouched for older builds.
#
# socat rides the bundle (v2): the vsock proxies are
# socat VSOCK-LISTEN units, so serve reachability must
# not wait for apt (2026-12-07: guest DNS never came up
# on the critical path and the boot failed before serve
# started). The Debian socat binary needs only libwrap
# beyond the base (libssl/libcrypto/libc are in fix10),
# so the bundle carries socat1 + libwrap behind a wrapper
# that sets LD_LIBRARY_PATH.
#
# Pins: node v22.23.5 linux-arm64 tarball SHA-256
# 8bd3dc69... (nodejs.org SHASUMS256), opencode v2.5.1
# linux-arm64 tarball SHA-256 6afc1b95... (anomalyco/opencode
# release SHA256SUMS), socat 1.8.0.3-1+deb13u1 + libwrap0
# 7.6.q-36 (Debian trixie arm64 .debs in bundle-work/debs).
# Bump OC_BUNDLE_VERSION in opencode-boot-v2.sh and the
# bundle SHA-256 pin there when the bundle changes.
# SPDX-License-Identifier: GPL-2.0-or-later
set -e
cd "$(dirname "$0")"
WORK="bundle-work"
mkdir -p "$WORK/stage/tools/node" "$WORK/stage/tools/units" "$WORK/stage/tools/socat/lib"
cd "$WORK"

NODE_VER="v22.23.5"
NODE_SHA="8bd3dc69"
OC_VER="v2.5.1"
OC_SHA="6afc1b953127381518082622e338aec53d4f11f4840d99c3123e3b8845f23372"

if [ ! -f node.tar.xz ]; then
  curl -fsSL "https://nodejs.org/dist/$NODE_VER/node-$NODE_VER-linux-arm64.tar.xz" -o node.tar.xz
fi
echo "$NODE_SHA  node.tar.xz" | sha256sum -c - >/dev/null 2>&1 || {
  echo "node tarball hash mismatch (pin is a prefix; verify against nodejs.org SHASUMS256.txt)" >&2
  sha256sum node.tar.xz
}
OC_TARBALL="opencode-$OC_VER.tar.gz"
if [ ! -f "$OC_TARBALL" ]; then
  curl -fsSL "https://github.com/anomalyco/opencode/releases/download/$OC_VER/opencode-linux-arm64.tar.gz" -o "$OC_TARBALL"
fi
echo "$OC_SHA  $OC_TARBALL" | sha256sum -c -

tar --no-same-owner -xJf node.tar.xz -C stage/tools/node --strip-components=1
tar --no-same-owner -xzf "$OC_TARBALL" -C stage/tools opencode
chmod +x stage/tools/opencode stage/tools/node/bin/*

# socat from the pinned Debian .debs: the binary plus
# libwrap (its only dependency the base lacks). The
# wrapper resolves its own directory so the bundle works
# wherever OC_TOOLS_DIR points (fixture tests included).
rm -rf socat-extract
mkdir -p socat-extract
dpkg-deb -x "debs/socat_1.8.0.3-1%2bdeb13u1_arm64.deb" socat-extract
dpkg-deb -x debs/libwrap0_7.6.q-36_arm64.deb socat-extract
install -m 0755 socat-extract/usr/bin/socat1 stage/tools/socat/socat.bin
install -m 0644 socat-extract/usr/lib/aarch64-linux-gnu/libwrap.so.0.7.6 stage/tools/socat/lib/libwrap.so.0.7.6
ln -sf libwrap.so.0.7.6 stage/tools/socat/lib/libwrap.so.0
cat > stage/tools/socat/socat <<'EOF'
#!/bin/sh
# Bundle socat: the binary needs libwrap, which the base
# image does not carry; point the loader at the copy
# beside this wrapper. Resolve symlinks first: the boot
# script links this wrapper into /usr/local/bin, and
# dirname "$0" would then name the link's directory.
SELF=$(readlink -f "$0" 2>/dev/null || echo "$0")
DIR=$(dirname "$SELF")
exec env LD_LIBRARY_PATH="$DIR/lib" "$DIR/socat.bin" "$@"
EOF
chmod +x stage/tools/socat/socat

cat > stage/tools/units/opencode-vsock-proxy.service <<'EOF'
[Unit]
Description=OpenCode vsock proxy (server port 4096)
After=network.target
[Service]
ExecStart=/opt/opencode-tools/socat/socat VSOCK-LISTEN:4096,fork TCP:127.0.0.1:4096
Restart=on-failure
RestartSec=2
[Install]
WantedBy=multi-user.target
EOF
cat > stage/tools/units/opencode-vsock-proxy-8000.service <<'EOF'
[Unit]
Description=OpenCode vsock proxy (app.py port 8000)
After=network.target
[Service]
ExecStart=/opt/opencode-tools/socat/socat VSOCK-LISTEN:8000,fork TCP:127.0.0.1:8000
Restart=on-failure
RestartSec=2
[Install]
WantedBy=multi-user.target
EOF
chmod 644 stage/tools/units/*.service

# Normalize modes before packing. The stage tree is built
# under this machine's umask (077 + setgid workspace), which
# produced 2770 directories and a 0770 wrapper in bundle v2:
# extracted as root in the guest, the termx user could not
# traverse /opt/opencode-tools/socat, socat never ran, and
# the boot died naming the wrong cause (2026-12-08 device
# log). Every directory 755, plain files 644, executables
# 755 — then prove it from the packed tar.
find stage -type d -exec chmod 755 {} +
find stage -type f -exec chmod 644 {} +
chmod 755 stage/tools/opencode stage/tools/node/bin/* stage/tools/socat/socat stage/tools/socat/socat.bin
(cd stage && tar -cJf ../tools.tar.xz tools)
python3 - <<'PYEOF'
import tarfile, sys
t = tarfile.open('tools.tar.xz')
bad = []
for m in t.getmembers():
    if m.isdir() and (m.mode & 0o005) != 0o005: bad.append((m.name, oct(m.mode)))
    if m.name.endswith(('socat/socat','socat/socat.bin','tools/opencode')) and (m.mode & 0o111) != 0o111: bad.append((m.name, oct(m.mode)))
if bad:
    print('bundle mode check FAILED:', bad); sys.exit(1)
print('bundle mode check: directories traversable, executables executable')
PYEOF
ls -la tools.tar.xz
sha256sum tools.tar.xz
echo "Pin this SHA-256 in opencode-boot-v2.sh (OC_BUNDLE_SHA256)"
echo "and in OCToolsInstall.m, then publish a NEW release tag"
echo "(never replace assets an older build pins):"
echo "gh release create tN tools.tar.xz boot.sh SHA256SUMS-tN"
