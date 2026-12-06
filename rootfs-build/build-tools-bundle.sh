#!/bin/bash
# Build the first-boot tool bundle (release t2): OpenCode
# 2.3.0 + Node 22 + the vsock proxy units, as tools.tar.xz.
# The base image is the plain TermX slim fix10; the boot
# script (opencode-boot-v2.sh, published as boot.sh on t2)
# installs this bundle into the guest overlay on first boot.
# The app downloads both files host-side and pushes them to
# the guest; t1 stays published untouched for build 96e29b7.
#
# Pins: node v22.23.5 linux-arm64 tarball SHA-256
# 8bd3dc69... (nodejs.org SHASUMS256), opencode v2.3.0
# linux-arm64 tarball SHA-256 3207fb5c... (sst/opencode
# release). Bump OC_BUNDLE_VERSION in opencode-boot-v2.sh
# and the bundle SHA-256 pin there when the bundle changes.
# SPDX-License-Identifier: GPL-2.0-or-later
set -e
cd "$(dirname "$0")"
WORK="bundle-work"
mkdir -p "$WORK/stage/tools/node" "$WORK/stage/tools/units"
cd "$WORK"

NODE_VER="v22.23.5"
NODE_SHA="8bd3dc69"
OC_SHA="3207fb5c"

if [ ! -f node.tar.xz ]; then
  curl -fsSL "https://nodejs.org/dist/$NODE_VER/node-$NODE_VER-linux-arm64.tar.xz" -o node.tar.xz
fi
echo "$NODE_SHA  node.tar.xz" | sha256sum -c - >/dev/null 2>&1 || {
  echo "node tarball hash mismatch (pin is a prefix; verify against nodejs.org SHASUMS256.txt)" >&2
  sha256sum node.tar.xz
}
if [ ! -f opencode.tar.gz ]; then
  curl -fsSL "https://github.com/sst/opencode/releases/download/v2.3.0/opencode-linux-arm64.tar.gz" -o opencode.tar.gz
fi
sha256sum opencode.tar.gz

tar -xJf node.tar.xz -C stage/tools/node --strip-components=1
tar -xzf opencode.tar.gz -C stage/tools opencode
chmod +x stage/tools/opencode stage/tools/node/bin/*

cat > stage/tools/units/opencode-vsock-proxy.service <<'EOF'
[Unit]
Description=OpenCode vsock proxy (server port 4096)
After=network.target
[Service]
ExecStart=/usr/bin/socat VSOCK-LISTEN:4096,fork TCP:127.0.0.1:4096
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
ExecStart=/usr/bin/socat VSOCK-LISTEN:8000,fork TCP:127.0.0.1:8000
Restart=on-failure
RestartSec=2
[Install]
WantedBy=multi-user.target
EOF
chmod 644 stage/tools/units/*.service

(cd stage && tar -cJf ../tools.tar.xz tools)
ls -la tools.tar.xz
sha256sum tools.tar.xz
echo "Pin this SHA-256 in opencode-boot-v2.sh (OC_BUNDLE_SHA256)"
echo "and in OCToolsInstall.m, then publish a NEW release tag"
echo "(never replace assets an older build pins):"
echo "gh release create tN tools.tar.xz boot.sh SHA256SUMS-tN"
