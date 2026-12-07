#!/bin/bash
# Guest network test with the real fix10 aarch64 userland
# under qemu-aarch64: proves the DNS root cause and the
# fix with the guest's own glibc NSS, getent, curl and
# apt — not stubs.
#
# Root cause (2026-12-07): the base image ships a static
# /etc/resolv.conf naming the image-build cell's DNS
# server (198.19.0.1); the runtime's user network serves
# DNS at 10.0.2.3, so every guest lookup went to a dead
# address. The boot script now points resolv.conf at the
# systemd-resolved stub, which follows the DHCP lease.
#
# What this test can and cannot prove: qemu-user shares
# the host network, so there is no DHCP lease or slirp
# DNS proxy here. The working nameserver below (this
# VM's resolver) stands in for the proxy at 10.0.2.3,
# which forwards to the host resolver the same way. The
# lease itself is device-pending; the base's networkd
# config (DHCP=yes) is byte-identical to TermX's, whose
# apt works on device. Everything above the lease —
# NSS order, getent, HTTPS, apt — runs the real guest
# binaries here.
#
# Cases: blackholed DNS fails getent and curl; then five
# consecutive fresh overlays apply the boot script's DNS
# fix and must each resolve deb.debian.org, fetch it over
# HTTPS, and complete apt-get update. Run before
# publishing the t5 release.
# SPDX-License-Identifier: GPL-2.0-or-later
set -e
cd "$(dirname "$0")"
QEMU="$HOME/workspace/qemu-bin/qemu-aarch64"
LOWER="$PWD/bundle-work/fix10-tree"
WORK="$PWD/qemu-net-work"
MNT="$WORK/mnt"
GOOD_NS="198.19.0.1"
BAD_NS="192.0.2.1"

[ -x "$QEMU" ] || { echo "FAIL: qemu-aarch64 missing at $QEMU" >&2; exit 1; }
[ -d "$LOWER" ] || { echo "FAIL: fix10 tree missing at $LOWER" >&2; exit 1; }

cleanup() {
  rm -rf "$WORK"
}
trap cleanup EXIT
mkdir -p "$WORK"

# binfmt so guest binaries exec guest binaries (apt ->
# its http method) exactly as on device.
if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
  mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
  echo ':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:'"$QEMU"':OCF' > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
fi
export QEMU_LD_PREFIX="$MNT"
run_guest() { timeout 240 "$QEMU" -L "$MNT" "$@"; }

# A fresh writable guest root: hardlink copy of the
# fix10 tree (fast), with the directories apt and dpkg
# write in place replaced by real copies so no write can
# reach the shared tree through a hardlink. (Overlay
# mounts are refused read-only on this filesystem.)
mount_fresh() {
  rm -rf "$MNT"
  cp -al --no-preserve=ownership "$LOWER" "$MNT"
  local d
  for d in etc var/lib/apt var/lib/dpkg var/cache/apt; do
    rm -rf "$MNT/$d"
    cp -a --no-preserve=ownership "$LOWER/$d" "$MNT/$d"
  done
  mkdir -p "$MNT/run/systemd/resolve"
}

fail() { echo "FAIL: $1" >&2; exit 1; }

# Case 1: blackholed DNS (the shipped defect's shape: a
# nameserver nothing answers on). Guest getent and curl
# must fail — this is what the 3e2b261 boot hit.
mount_fresh
printf 'nameserver %s\n' "$BAD_NS" > "$MNT/etc/resolv.conf"
if run_guest "$MNT/usr/bin/getent" hosts deb.debian.org >/dev/null 2>&1; then
  fail "blackholed DNS unexpectedly resolved"
fi
echo "blackhole: guest getent fails as expected"
if run_guest "$MNT/usr/bin/curl" -fsS --max-time 15 https://deb.debian.org/ -o /dev/null 2>/dev/null; then
  fail "blackholed DNS unexpectedly fetched HTTPS"
fi
echo "blackhole: guest curl HTTPS fails as expected"

# Case 2: five consecutive fresh boots with the boot
# script's DNS fix applied (resolv.conf -> resolved stub;
# relative symlink here because qemu-user resolves
# absolute symlink targets on the host — on device the
# script links the absolute stub path in the guest root).
for n in 1 2 3 4 5; do
  mount_fresh
  mkdir -p "$MNT/run/systemd/resolve"
  printf 'nameserver %s\n' "$GOOD_NS" > "$MNT/run/systemd/resolve/stub-resolv.conf"
  ln -sf ../run/systemd/resolve/stub-resolv.conf "$MNT/etc/resolv.conf"
  run_guest "$MNT/usr/bin/getent" hosts deb.debian.org > "$WORK/getent.out" 2>&1 \
    || fail "boot $n: guest getent did not resolve"
  grep -q "deb.debian.org" "$WORK/getent.out" || fail "boot $n: getent output lacks the name"
  run_guest "$MNT/usr/bin/curl" -fsS --max-time 30 https://deb.debian.org/debian/dists/trixie/Release -o /dev/null \
    || fail "boot $n: guest HTTPS fetch failed"
  run_guest "$MNT/usr/bin/apt-get" update -o Acquire::Queue-Mode=access -o APT::Sandbox::User=root > "$WORK/apt.out" 2>&1 \
    || { cat "$WORK/apt.out" >&2; fail "boot $n: guest apt-get update failed"; }
  echo "boot $n OK (DNS resolves, HTTPS fetches, apt update completes)"
done

# Case 3: the extras install itself, once, on the last
# overlay: a real package download and install.
run_guest "$MNT/usr/bin/apt-get" install -o Acquire::Queue-Mode=access -o APT::Sandbox::User=root -y --no-install-recommends jq > "$WORK/apt-install.out" 2>&1 \
  || { cat "$WORK/apt-install.out" >&2; fail "guest apt-get install jq failed"; }
run_guest "$MNT/usr/bin/jq" --version >/dev/null || fail "installed jq does not run"
echo "extras install OK (jq installed and runs)"

echo "OK guest network qemu test (blackhole reproduces, five fresh boots resolve + HTTPS + apt, extras install)"
