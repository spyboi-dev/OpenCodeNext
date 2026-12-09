#!/bin/bash
# OpenCode guest boot: everything that must happen before the
# server answers. The guest image is the plain TermX slim base
# (148 MB); the OpenCode tools live in a bundle this script
# installs into the persistent overlay on first boot:
#
#   1. Tools: receive the bundle (OpenCode + Node + socat
#      + vsock units) from the app over the vsock bridge,
#      verify its SHA-256, extract to /opt/opencode-tools,
#      link the binaries into /usr/local/bin, start the
#      vsock proxies, and write the bundle marker. The app
#      downloads the bundle itself and pushes it in, so
#      first boot never depends on guest DNS (2026-12-07:
#      a guest-side curl ran before networking settled, DNS
#      failed, and the boot hung). Later boots see the
#      marker and skip straight to serve, so they work
#      offline. The apt extras (git, jq, ripgrep, python3)
#      install in the background AFTER the server is
#      listening: serve needs only the bundle, and a slow
#      or missing guest network must never hold the first
#      boot hostage (2026-12-07: the apt gate failed the
#      boot before serve started). Extras carry their own
#      marker and retry on the next boot until they land.
#   2. DNS: the slim base ships a static /etc/resolv.conf
#      rendered for the image-build cell (nameserver
#      198.19.0.1); the runtime's user network serves DNS
#      at 10.0.2.3 via DHCP, and NSS is "files dns", so
#      every lookup went to a dead server and guest
#      networking never came up. This script points
#      resolv.conf at the systemd-resolved stub (which
#      serves the DHCP DNS), idempotently, on every boot.
#   2. The browser recipe: a global AGENTS.md teaching the
#      agent to install Chromium + playwright-core on demand.
#   3. Home and config migration, the service config, and
#      the serve launch with its listening check.
#
# The app downloads this script itself, keeps it at
# /usr/local/bin/opencode-boot.sh in the overlay, and
# pushes it in over the vsock bridge when the overlay
# copy is stale (hash-checked in the typed line before it
# replaces the live script). It invokes the script with
# short typed lines, because typed multi-line scripts lose
# whole groups on the serial console while the shell is
# busy (device logs 2026-12-06).
#
# The server password arrives in OPENCODE_SERVER_PASSWORD,
# exported by the app with echo off; it is never typed here.
# Output goes to the console (the app watches for the
# "server listening" and PROGRESS markers) and to
# /tmp/opencode-boot.log, so a failed boot names its step.
#
# The OC_* roots default to the real guest paths; the fixture
# test overrides them to run this exact script against a
# scratch tree.
# SPDX-License-Identifier: GPL-2.0-or-later

OC_BOOT_LOG="${OC_BOOT_LOG:-/tmp/opencode-boot.log}"

# First actions, before anything that can fail: name this
# run on the console and create the boot log, so even a
# script that dies in its first seconds leaves a marker
# and a file. 2026-12-07 the t3 script exited on device
# with no output and no boot log at all, and the startup
# window sat frozen with nothing to name. The EXIT trap
# names any nonzero exit that did not reach a listening
# server; OC_BOOT_OK is set when the server answers.
echo "OC-BOOTSTRAP-START"
: > "$OC_BOOT_LOG" 2>/dev/null || true
echo "OC-BOOTSTRAP-START" >> "$OC_BOOT_LOG" 2>/dev/null || true
OC_BOOT_OK=0
trap 'rc=$?; if [ $rc -ne 0 ] && [ "$OC_BOOT_OK" != 1 ]; then echo "ERROR [engine] boot script failed (exit $rc)"; fi' EXIT
set -o pipefail

# Per-stage timing, so a device log proves where every
# second of the boot went (2026-12-08: warm boots read
# 10-15 s against ec06304's ~4 s after login, with no
# stage breakdown to name the cost). TIMING lines carry
# elapsed since script start and the stage's own delta.
OC_T0=$(date +%s%3N 2>/dev/null || echo 0)
OC_TLAST=$OC_T0
timing() {
  local now ms delta
  now=$(date +%s%3N 2>/dev/null || echo "$OC_T0")
  ms=$((now - OC_T0))
  delta=$((now - OC_TLAST))
  OC_TLAST=$now
  echo "TIMING stage=$1 elapsed=${ms}ms delta=${delta}ms"
}

OC_OLD_HOME="${OC_OLD_HOME:-/home/termux}"
OC_HOME="${OC_HOME:-/home/termx}"
OC_ROOT_HOME="${OC_ROOT_HOME:-/root}"
OC_SERVE_LOG="${OC_SERVE_LOG:-/tmp/opencode-serve.log}"
OC_TOOLS_DIR="${OC_TOOLS_DIR:-/opt/opencode-tools}"
OC_BIN_DIR="${OC_BIN_DIR:-/usr/local/bin}"
OC_SYSTEMD_DIR="${OC_SYSTEMD_DIR:-/etc/systemd/system}"
OC_TMP_DIR="${OC_TMP_DIR:-/tmp}"
OC_BUNDLE_VERSION="${OC_BUNDLE_VERSION:-3}"
OC_BUNDLE_SHA256="${OC_BUNDLE_SHA256:-7a0514eb9f23ee3eda0a15721bde42a97a2e53918379700556f256bd365743b2}"
OC_BUNDLE_SIZE="${OC_BUNDLE_SIZE:-121922160}"
# Guest TCP port the bundle receiver listens on. The app
# pushes the bundle here through tx-vsock-bridge (vsock
# 5999 -> this port) when it sees the OC-RECV line.
OC_RECV_PORT="${OC_RECV_PORT:-4098}"
# Seconds the background apt-extras network wait allows.
# Serve is already listening by then; the bound only
# decides when extras defer to the next boot.
OC_NET_WAIT_SECONDS="${OC_NET_WAIT_SECONDS:-300}"
OC_APT_PACKAGES="${OC_APT_PACKAGES:-git jq ripgrep python3}"
OC_AGENTS_VERSION="${OC_AGENTS_VERSION:-3}"
OC_RESOLV_CONF="${OC_RESOLV_CONF:-/etc/resolv.conf}"
OC_RESOLV_STUB="${OC_RESOLV_STUB:-/run/systemd/resolve/stub-resolv.conf}"
OC_SELF="${OC_SELF:-$0}"

# First-boot tool install. Everything lands in the overlay
# (the base image is read-only), so it persists across boots
# and base updates. The marker is written last: a boot that
# dies mid-install retries the whole install next time, and
# every step here is idempotent. A failure names itself and
# stops the boot — serve without its tools would only fail
# later and quieter.
# The tool links are (re)made on every boot, marker or not:
# a link fix in a script update must reach installs that
# already carry the marker.
link_one() {
  # A link already pointing at its target costs one
  # readlink and no sudo: six unconditional sudo ln calls
  # were part of every warm boot's critical path.
  [ "$(readlink "$2" 2>/dev/null)" = "$1" ] && return 0
  sudo ln -sf "$1" "$2"
}

link_tools() {
  link_one "$OC_TOOLS_DIR/opencode" "$OC_BIN_DIR/opencode" || { echo "ERROR [tools] Couldn't link the tools"; return 1; }
  link_one "$OC_TOOLS_DIR/node/bin/node" "$OC_BIN_DIR/node" || { echo "ERROR [tools] Couldn't link the tools"; return 1; }
  # socat rides the bundle behind a wrapper (libwrap is
  # not in the base); the vsock proxy units and the
  # post-serve swap call it through this link.
  link_one "$OC_TOOLS_DIR/socat/socat" "$OC_BIN_DIR/socat" || { echo "ERROR [tools] Couldn't link the tools"; return 1; }
  # npm/npx/corepack are relative symlinks inside node/bin
  # (../lib/node_modules/...): link their real targets, or
  # the link resolves against $OC_BIN_DIR and breaks.
  link_one "$OC_TOOLS_DIR/node/lib/node_modules/npm/bin/npm-cli.js" "$OC_BIN_DIR/npm" || { echo "ERROR [tools] Couldn't link the tools"; return 1; }
  link_one "$OC_TOOLS_DIR/node/lib/node_modules/npm/bin/npx-cli.js" "$OC_BIN_DIR/npx" || { echo "ERROR [tools] Couldn't link the tools"; return 1; }
  link_one "$OC_TOOLS_DIR/node/lib/node_modules/corepack/dist/corepack.js" "$OC_BIN_DIR/corepack" || { echo "ERROR [tools] Couldn't link the tools"; return 1; }
}

# Receive the tool bundle from the app. An accept-loop
# perl listener (perl ships in the base image; python3
# and socat do not) hash-checks every received copy and
# replies OK only on a match — BAD otherwise, then it
# accepts again — so a refused bridge stream, a probe
# connection, or a damaged copy can never burn the one
# accept and wedge the boot (2026-12-07: stuck at 10%).
# The app retries until OK, so arrival is proven by the
# receiver's own hash check; the wait below verifies
# size + SHA-256 again before anything is extracted.
# The receiver signals readiness with a file before the
# OC-RECV line goes out, so the app never pushes at a
# port that is not listening yet.
recv_bundle() {
  local bundle="$OC_TMP_DIR/tools.tar.xz"
  local ready="$OC_TMP_DIR/tools-recv.ready"
  local done_file="$OC_TMP_DIR/tools-recv.done"
  rm -f "$bundle" "$ready" "$done_file"
  cat >"$OC_TMP_DIR/recv.pl" <<'PERL'
use IO::Socket::INET;
my ($port, $file, $hash, $ready, $done, $size) = @ARGV;
$SIG{PIPE} = "IGNORE";
$SIG{ALRM} = sub { exit 2 };
alarm 600;
my $s = IO::Socket::INET->new(LocalPort => $port, Listen => 5, ReuseAddr => 1) or die "listen: $!";
open(R, ">", $ready) or die "ready: $!";
close R;
while (my $c = $s->accept) {
  open(F, ">", $file) or die "open: $!";
  binmode F;
  # Read exactly the expected byte count: the verdict
  # must not depend on EOF travelling through the bridge
  # (a half-close that never propagates would leave both
  # sides waiting). A short read is a damaged copy.
  my $got = 0;
  while ($got < $size) {
    my $n = sysread($c, my $b, 65536);
    last if !defined $n || $n == 0;
    syswrite(F, $b);
    $got += $n;
  }
  close F;
  if ($got == $size) {
    my $h = `sha256sum $file`;
    if ($h =~ /^$hash/) {
      print $c "OK\n";
      close $c;
      open(D, ">", $done) or die "done: $!";
      close D;
      exit 0;
    }
  }
  print $c "BAD\n";
  close $c;
}
PERL
  # The receiver's stdout/stderr go to a file, never the
  # boot log pipe: a receiver still blocked in accept()
  # would otherwise hold the tee pipe open after a failed
  # receive, the boot script would never exit, and the
  # shell prompt Try Again waits for would never return.
  pkill -f "$OC_TMP_DIR/recv.pl" 2>/dev/null
  sleep 0.2
  setsid perl "$OC_TMP_DIR/recv.pl" "$OC_RECV_PORT" "$bundle" "$OC_BUNDLE_SHA256" "$ready" "$done_file" "$OC_BUNDLE_SIZE" >"$OC_TMP_DIR/tools-recv.log" 2>&1 </dev/null &
  local recv_pid=$!
  local i
  for i in $(seq 25); do
    [ -f "$ready" ] && break
    sleep 0.2
  done
  if [ ! -f "$ready" ]; then
    kill "$recv_pid" 2>/dev/null
    echo "ERROR [download] Couldn't download the tools — the guest receiver didn't start. Tap Try Again"
    return 1
  fi
  echo "OC-RECV tools.tar.xz $OC_RECV_PORT"
  echo "PROGRESS 25 Receiving tools"
  local prev=-1 stable=0 size
  for i in $(seq "${OC_RECV_WAIT_TRIES:-480}"); do
    size=$(stat -c %s "$bundle" 2>/dev/null || echo 0)
    if [ -f "$done_file" ] && [ "$size" = "$OC_BUNDLE_SIZE" ]; then
      timing receive
      echo "PROGRESS 35 Verifying tools"
      if echo "$OC_BUNDLE_SHA256  $bundle" | sha256sum -c - >/dev/null 2>&1; then
        timing verify
        kill "$recv_pid" 2>/dev/null
        echo "Tools bundle received ($size bytes, hash verified)"
        return 0
      fi
      kill "$recv_pid" 2>/dev/null
      rm -f "$bundle"
      echo "ERROR [download] The tools download is damaged — tap Try Again"
      return 1
    fi
    if [ "$size" -gt 0 ] && [ "$size" = "$prev" ]; then
      stable=$((stable + 1))
    else
      stable=0
    fi
    prev=$size
    # Size stopped moving short of the full bundle: the
    # push died. Name it now instead of waiting out the
    # whole window. A receiver that exited without the
    # done file (alarm, bind failure) is named too.
    if [ "$stable" -ge 10 ] || ! kill -0 "$recv_pid" 2>/dev/null; then
      kill "$recv_pid" 2>/dev/null
      echo "ERROR [download] Couldn't download the tools — the guest didn't receive them. Tap Try Again"
      return 1
    fi
    if [ $((i % 4)) -eq 0 ]; then
      echo "PROGRESS 28 Receiving tools · $((size / 1000000)) MB"
    fi
    sleep 0.5
  done
  kill "$recv_pid" 2>/dev/null
  echo "ERROR [download] Couldn't download the tools — the guest didn't receive them. Tap Try Again"
  return 1
}

# The slim base ships a static /etc/resolv.conf rendered
# for the image-build cell (nameserver 198.19.0.1). The
# runtime's user network is 10.0.2.0/24 with its DNS
# proxy at 10.0.2.3, handed out by DHCP, and NSS is
# "files dns" — glibc reads resolv.conf directly, so
# every lookup went to a dead server and the guest
# network never came up (2026-12-07 device log: route
# and resolved fine, getent dead for the whole wait).
# Point resolv.conf at the systemd-resolved stub, which
# serves the DHCP-provided DNS. Idempotent; the symlink
# lands in the overlay and persists.
fix_dns() {
  local target
  target=$(readlink "$OC_RESOLV_CONF" 2>/dev/null || true)
  if [ "$target" = "$OC_RESOLV_STUB" ]; then
    echo "DNS: resolv.conf already the resolved stub"
    return 0
  fi
  if sudo ln -sf "$OC_RESOLV_STUB" "$OC_RESOLV_CONF"; then
    echo "DNS: resolv.conf now points at the resolved stub (was: ${target:-static file})"
  else
    echo "DNS: couldn't replace resolv.conf (continuing)"
  fi
}

# One diagnostics block for the network step, success or
# failure, so a device log discriminates lease vs route
# vs DNS in one read. Bounded: every command is short.
net_diag() {
  echo "NETDIAG begin"
  ip -4 addr show eth0 2>/dev/null | grep -E "inet |state" || echo "NETDIAG no eth0 address output"
  ip route show default 2>/dev/null || echo "NETDIAG no default route"
  echo "NETDIAG resolv.conf -> $(readlink "$OC_RESOLV_CONF" 2>/dev/null || echo static)"
  grep nameserver "$OC_RESOLV_CONF" 2>/dev/null || true
  timeout 5 networkctl status eth0 2>/dev/null | grep -E "State|Address|Gateway|DNS" || echo "NETDIAG networkctl unavailable"
  timeout 5 resolvectl status eth0 2>/dev/null | grep -E "DNS Servers|Current DNS" || echo "NETDIAG resolvectl unavailable"
  echo "NETDIAG end"
}

# Background network wait for the apt extras. Serve is
# already listening; this only decides when extras run.
# Checks the three things apt actually needs, in order:
# a DHCP lease (global address), a default route, and a
# resolving name server through the same NSS path apt
# uses. One networkd/resolved restart if no lease has
# arrived by 45 s. Heartbeats name which leg is missing.
wait_for_network_bg() {
  local waited=0 restarted=0 lease route dns
  while [ "$waited" -lt "$OC_NET_WAIT_SECONDS" ]; do
    lease=0; route=0; dns=0
    ip -4 addr show eth0 scope global 2>/dev/null | grep -q "inet " && lease=1
    ip route show default 2>/dev/null | grep -q . && route=1
    getent hosts deb.debian.org >/dev/null 2>&1 && dns=1
    if [ "$lease" = 1 ] && [ "$route" = 1 ] && [ "$dns" = 1 ]; then
      echo "APT network ready (lease, route, DNS after ${waited}s)"
      net_diag
      return 0
    fi
    if [ "$waited" -ge 45 ] && [ "$lease" = 0 ] && [ "$restarted" = 0 ]; then
      restarted=1
      echo "APT no DHCP lease after 45s — restarting networkd and resolved once"
      sudo systemctl restart systemd-networkd systemd-resolved 2>/dev/null || true
    fi
    if [ $((waited % 15)) -eq 0 ]; then
      echo "APT waiting for network · lease=$lease route=$route dns=$dns · ${waited}s"
    fi
    sleep 2
    waited=$((waited + 2))
  done
  echo "APT network not ready after ${OC_NET_WAIT_SECONDS}s"
  net_diag
  return 1
}

# The apt extras (git, jq, ripgrep, python3), installed
# in the background after serve is listening. Never
# fails the boot: a network or apt failure defers to
# the next boot with the reason in the log. The marker
# is written only on success.
apt_extras() {
  local marker="$OC_TOOLS_DIR/.apt-ready"
  if [ -f "$marker" ]; then
    echo "APT extras already installed"
    return 0
  fi
  fix_dns
  if ! wait_for_network_bg; then
    echo "APT extras deferred: no guest network yet (retries next boot)"
    return 0
  fi
  export DEBIAN_FRONTEND=noninteractive
  local attempt update_ok=0 apt_ok=0
  for attempt in 1 2; do
    if sudo apt-get update -o Acquire::Queue-Mode=access; then
      update_ok=1
      break
    fi
    echo "APT package list attempt $attempt failed"
    sleep 5
  done
  if [ "$update_ok" != 1 ]; then
    echo "APT extras deferred: package list failed (retries next boot)"
    return 0
  fi
  for attempt in 1 2; do
    if sudo apt-get install -o Acquire::Queue-Mode=access -y --no-install-recommends $OC_APT_PACKAGES; then
      apt_ok=1
      break
    fi
    echo "APT package install attempt $attempt failed"
    sleep 5
  done
  if [ "$apt_ok" != 1 ]; then
    echo "APT extras deferred: package install failed (retries next boot)"
    return 0
  fi
  echo "1" | sudo tee "$marker" >/dev/null
  echo "APT extras ready"
  return 0
}

# The whole vsock bridge depends on socat's VSOCK-LISTEN.
# Run the exact binary the units exec (the /usr/local/bin
# link, through the wrapper), and separate the two ways
# this can fail: the binary does not run at all (missing
# library, bad modes) vs it runs without VSOCK compiled
# in. v2 conflated them and named the wrong one. Output
# goes via files, not pipes: grep -q closes a pipe on
# its first match, socat dies on SIGPIPE, and pipefail
# then fails the check for a socat that has the support.
# The verdict is cached per bundle version + hash: a warm
# boot reads the cache instead of re-running the proof,
# and a bundle change re-proves by execution.
prove_socat() {
  local cache="$OC_TOOLS_DIR/.socat-ok-v$OC_BUNDLE_VERSION"
  if [ -f "$cache" ] && [ "$(cat "$cache" 2>/dev/null)" = "$OC_BUNDLE_SHA256" ]; then
    echo "socat: WITH_VSOCK 1 · VSOCK-LISTEN present (cached proof, bundle v$OC_BUNDLE_VERSION)"
    return 0
  fi
  if ! "$OC_BIN_DIR/socat" -V > "$OC_TMP_DIR/socat-v.txt" 2> "$OC_TMP_DIR/socat-v.err"; then
    echo "ERROR [bridge] socat in the tools bundle does not run: $(head -1 "$OC_TMP_DIR/socat-v.err" 2>/dev/null)"
    return 1
  fi
  "$OC_BIN_DIR/socat" -hh > "$OC_TMP_DIR/socat-hh.txt" 2>&1 || true
  if ! grep -q "WITH_VSOCK 1" "$OC_TMP_DIR/socat-v.txt" || ! grep -q "VSOCK-LISTEN" "$OC_TMP_DIR/socat-hh.txt"; then
    echo "socat features: $(grep -i vsock "$OC_TMP_DIR/socat-v.txt" | head -1)"
    echo "ERROR [bridge] socat has no VSOCK-LISTEN support"
    return 1
  fi
  echo "socat: $(sed -n 2p "$OC_TMP_DIR/socat-v.txt" | cut -c1-60) · WITH_VSOCK 1 · VSOCK-LISTEN present"
  echo "$OC_BUNDLE_SHA256" | sudo tee "$cache" >/dev/null || true
  return 0
}

# Cheap warm-boot verification: the marker names the
# pinned bundle version (legacy markers carry the version
# alone; current markers carry version + bundle SHA-256)
# and the serve-critical binaries are present and
# executable. Anything else takes the full install path.
tools_current() {
  local marker="$OC_TOOLS_DIR/.installed-v$OC_BUNDLE_VERSION"
  [ -f "$marker" ] || return 1
  local have
  have=$(cat "$marker" 2>/dev/null)
  case "$have" in
    "$OC_BUNDLE_VERSION"|"$OC_BUNDLE_VERSION $OC_BUNDLE_SHA256") ;;
    *) return 1 ;;
  esac
  [ -x "$OC_TOOLS_DIR/opencode" ] || return 1
  [ -x "$OC_TOOLS_DIR/node/bin/node" ] || return 1
  [ -x "$OC_TOOLS_DIR/socat/socat" ] || return 1
  [ -f "$OC_SYSTEMD_DIR/opencode-vsock-proxy.service" ] || return 1
  return 0
}

install_tools() {
  local marker="$OC_TOOLS_DIR/.installed-v$OC_BUNDLE_VERSION"
  if tools_current; then
    # Warm boot: no bundle receive, no hash, no extract,
    # no chmod walk. OC-TOOLS-CURRENT tells the app the
    # tools stage is complete without a push.
    echo "OC-TOOLS-CURRENT v$OC_BUNDLE_VERSION"
    echo "Tools already installed (bundle v$OC_BUNDLE_VERSION)"
    link_tools || return 1
    prove_socat || return 1
    # The proxy units are enabled, so systemd starts them
    # with the guest; start them here only if one is not
    # up yet, so the host's first probe never waits on a
    # proxy that is still coming up.
    if ! systemctl is-active --quiet opencode-vsock-proxy.service 2>/dev/null; then
      sudo systemctl start opencode-vsock-proxy.service opencode-vsock-proxy-8000.service tx-vsock-bridge.service || { echo "ERROR [bridge] Couldn't start the vsock proxies"; return 1; }
    fi
    # Upgrade a legacy version-only marker in place; the
    # cheap verification above already proved the tree.
    if [ "$(cat "$marker" 2>/dev/null)" != "$OC_BUNDLE_VERSION $OC_BUNDLE_SHA256" ]; then
      echo "$OC_BUNDLE_VERSION $OC_BUNDLE_SHA256" | sudo tee "$marker" >/dev/null || true
    fi
    timing tools
    return 0
  fi
  echo "PROGRESS 15 Installing tools"
  local bundle="$OC_TMP_DIR/tools.tar.xz"
  recv_bundle || return 1
  echo "PROGRESS 50 Extracting tools"
  sudo mkdir -p "$OC_TOOLS_DIR" || { echo "ERROR [tools] Couldn't create $OC_TOOLS_DIR"; return 1; }
  if ! sudo tar -xJf "$bundle" -C "$OC_TOOLS_DIR" --strip-components=1; then
    echo "ERROR [tools] Couldn't extract the tools"
    return 1
  fi
  timing extract
  rm -f "$bundle"
  # Bundle v2 shipped 2770 directories (build-machine
  # umask): extracted as root, the termx user could not
  # traverse the socat folder and the boot died blaming
  # socat's features (2026-12-08). v3 normalizes modes at
  # pack time; normalize again here so no bundle can lock
  # the guest user out of its own tools. This walk runs
  # only right after an extract, never on a warm boot.
  sudo chmod -R a+rX "$OC_TOOLS_DIR" || { echo "ERROR [tools] Couldn't open the tools folder"; return 1; }
  timing chmod
  link_tools || return 1
  sudo install -m 0644 "$OC_TOOLS_DIR/units/opencode-vsock-proxy.service" "$OC_SYSTEMD_DIR/opencode-vsock-proxy.service" || { echo "ERROR [bridge] Couldn't install the vsock proxies"; return 1; }
  sudo install -m 0644 "$OC_TOOLS_DIR/units/opencode-vsock-proxy-8000.service" "$OC_SYSTEMD_DIR/opencode-vsock-proxy-8000.service" || { echo "ERROR [bridge] Couldn't install the vsock proxies"; return 1; }
  prove_socat || return 1
  timing socat
  echo "PROGRESS 60 Starting vsock proxies"
  sudo systemctl daemon-reload
  if ! sudo systemctl enable --now opencode-vsock-proxy.service opencode-vsock-proxy-8000.service tx-vsock-bridge.service; then
    echo "ERROR [bridge] Couldn't start the vsock proxies"
    return 1
  fi
  timing proxies
  # The marker lands now: the bundle hash already proved
  # the tree's bytes, socat is proven by execution, and
  # the serve launch + listening check below prove the
  # server binary runs. The --version cosmetics run after
  # listening (tools-versions mode), off the critical
  # path.
  echo "$OC_BUNDLE_VERSION $OC_BUNDLE_SHA256" | sudo tee "$marker" >/dev/null
  echo "Tools installed (bundle v$OC_BUNDLE_VERSION)"
  timing tools
  return 0
}

# The browser recipe as a global instruction: OpenCode loads
# $HOME/.config/opencode/AGENTS.md as global instructions for
# every session (serve runs as root, so the root config is
# the global one). Written only when absent or when our
# marker version is older, so user edits survive; a user who
# deletes the marker line keeps their file untouched.
install_browser_recipe() {
  local agents="$OC_ROOT_HOME/.config/opencode/AGENTS.md"
  sudo mkdir -p "$OC_ROOT_HOME/.config/opencode" || { echo "ERROR [server] Couldn't create the OpenCode config folder"; return 1; }
  if [ -f "$agents" ]; then
    local have
    have=$(grep -o 'opencode-browser-recipe v[0-9]*' "$agents" 2>/dev/null | head -n1 | grep -o '[0-9]*$')
    if [ -n "$have" ] && [ "$have" -ge "$OC_AGENTS_VERSION" ]; then
      echo "Browser recipe already installed (v$have)"
      return 0
    fi
    if [ -z "$have" ]; then
      echo "Browser recipe: user AGENTS.md present without our marker — leaving it untouched"
      return 0
    fi
  fi
  if ! sudo tee "$agents" >/dev/null <<EOF
<!-- opencode-browser-recipe v$OC_AGENTS_VERSION -->

# Browser on demand

When a task needs a real browser (JS-heavy pages, clicking, forms, screenshots), install one in this guest. Check first, install only if missing:

\`\`\`sh
command -v chromium >/dev/null 2>&1 || { apt-get update && apt-get install -y --no-install-recommends chromium; }
npm ls -g playwright-core >/dev/null 2>&1 || npm install -g playwright-core
\`\`\`

The install persists in the guest overlay, so later tasks reuse it. Drive the browser with playwright-core and the system Chromium. Run scripts with NODE_PATH set to the global modules folder, or the require will not resolve:

\`\`\`sh
NODE_PATH=\$(npm root -g) node browser-task.js
\`\`\`\n
\`\`\`js
const { chromium } = require('playwright-core');
const browser = await chromium.launch({
  executablePath: '/usr/bin/chromium',
  args: ['--no-sandbox', '--disable-gpu', '--disable-dev-shm-usage'],
});
const page = await browser.newPage();
await page.goto('https://example.com', { waitUntil: 'networkidle' });
await page.screenshot({ path: 'screenshot.png' });
await browser.close();
\`\`\`

Save screenshots inside the project directory so the app can show them. Always close the browser when done: guest RAM is shared with the OpenCode server. For plain reading of static pages, prefer curl or fetch over launching a browser.

# Extra packages

git, jq, ripgrep, and python3 install in the background after first boot; the marker /opt/opencode-tools/.apt-ready appears when they are ready. If a task needs one before the marker exists, install it directly: apt-get update && apt-get install -y --no-install-recommends <package>.
EOF
  then
    echo "ERROR [server] Couldn't write the browser recipe"
    return 1
  fi
  echo "Browser recipe installed (v$OC_AGENTS_VERSION)"
}

main() {
  if [ -z "$OPENCODE_SERVER_PASSWORD" ]; then
    echo "ERROR [server] OPENCODE_SERVER_PASSWORD is not set"
    return 1
  fi

  fix_dns
  timing dns
  install_tools || return 1
  install_browser_recipe || return 1
  timing recipe

  # Home migration (compat): overlays from the pre-rename
  # image carry the old home directory with the server's
  # state and the user's files. Move its contents into the
  # current home once, then leave a symlink at the old path
  # so old sessions' stored paths keep resolving. Runs
  # before serve starts; a failure logs by name and serve
  # still starts. Idempotent: the symlink (or no old home)
  # makes later boots log "nothing to move".
  if [ -d "$OC_OLD_HOME" ] && [ ! -L "$OC_OLD_HOME" ]; then
    sudo cp -a "$OC_OLD_HOME/." "$OC_HOME/" && sudo rm -rf "$OC_OLD_HOME" && sudo ln -s "$OC_HOME" "$OC_OLD_HOME" && echo "Home migration: moved $OC_OLD_HOME contents to $OC_HOME" || echo "Home migration failed"
  else
    echo "Home migration: nothing to move"
  fi

  # Config migration: serve runs as root with HOME=/root,
  # so OpenCode's config, data, and state live under /root.
  # Move the termx copies there once (provider auth and
  # sessions move with them), then symlink the termx paths
  # back so a termx-shell `opencode` sees the same config.
  # /root becomes traversable (711) so the symlinks resolve
  # for termx. Idempotent: a symlink or an absent source
  # skips. Failure logs and serve still starts.
  # Fast path: every termx path already symlinks to its
  # root target and /root is traversable — the migration
  # is done, so skip the mkdir/chmod/walk entirely.
  local config_ready=1
  for d in .config/opencode .local/share/opencode .local/state/opencode; do
    [ "$(readlink "$OC_HOME/$d" 2>/dev/null)" = "$OC_ROOT_HOME/$d" ] || config_ready=0
    [ -d "$OC_ROOT_HOME/$d" ] || config_ready=0
  done
  [ "$(stat -c %a "$OC_ROOT_HOME" 2>/dev/null)" = "711" ] || config_ready=0
  if [ "$config_ready" = 1 ]; then
    echo "Config migration: already in place"
  else
    sudo mkdir -p "$OC_ROOT_HOME/.config/opencode" "$OC_ROOT_HOME/.local/share/opencode" "$OC_ROOT_HOME/.local/state/opencode" || { echo "ERROR [server] Couldn't create the OpenCode config folders"; return 1; }
    sudo chmod 711 "$OC_ROOT_HOME" || { echo "ERROR [server] Couldn't open the OpenCode config folders"; return 1; }
    for d in .config/opencode .local/share/opencode .local/state/opencode; do
      s="$OC_HOME/$d"
      r="$OC_ROOT_HOME/$d"
      if [ -d "$s" ] && [ ! -L "$s" ]; then
        if [ -e "$r" ] && [ -n "$(ls -A "$r")" ]; then
          sudo cp -a "$s/." "$r/" && sudo rm -rf "$s"
        else
          sudo rm -rf "$r" && sudo mv "$s" "$r"
        fi && sudo ln -s "$r" "$s" && echo "Config migration: $d" || echo "Config migration failed $d"
      elif [ ! -e "$s" ]; then
        mkdir -p "$(dirname "$s")" && ln -s "$r" "$s"
      fi
    done
  fi
  timing migrations

  # Server speed tuning, verified against the pinned 2.3.0
  # binary/source (env names and config keys read from the
  # shipped binary, not guessed): no update checks, no
  # periodic models-catalog refresh (the bundled snapshot
  # and KV cache still supply the model list), no sharing,
  # no formatters, no LSP config work, no warming, watcher
  # ignores for heavy dirs. Snapshots stay enabled: the
  # chat's Changes/Revert depends on them. Filewatcher
  # stays enabled: project file changes must keep flowing.
  # The config rides OPENCODE_CONFIG_CONTENT so a user
  # opencode.json in the guest is never overwritten.
  export OPENCODE_DISABLE_AUTOUPDATE=1
  export OPENCODE_DISABLE_MODELS_FETCH=1
  # Provider stream timeouts (2.3.0 Provider.Settings): the
  # guest reaches providers through NAT, and a model that
  # thinks quietly between streamed chunks must not be read
  # as a dropped connection. Generous chunk/header windows
  # for the built-in provider route; TCP keepalives below
  # keep the NAT mapping warm meanwhile.
  export OPENCODE_CONFIG_CONTENT='{"update":"disable","share":"disabled","formatter":false,"lsp":false,"warming":false,"providers":{"opencode":{"settings":{"chunkTimeout":300000,"headerTimeout":120000,"timeout":600000}}},"watcher":{"ignore":["node_modules",".git","dist","build","target",".next",".cache","__pycache__",".venv","venv",".local",".config","tmp",".npm",".bun"]}}'
  if [ "$(sysctl -n net.ipv4.tcp_keepalive_time 2>/dev/null)" != "60" ]; then
    sudo sysctl -w net.ipv4.tcp_keepalive_time=60 net.ipv4.tcp_keepalive_intvl=15 net.ipv4.tcp_keepalive_probes=4 >/dev/null 2>&1 || true
  fi
  echo "PROGRESS 90 Starting server"
  timing serve-launch

  # The service config lives with the root config; sudo tee
  # writes it without the password ever being typed
  # literally (it rides the environment variable). Serve
  # runs in --service mode so clients find our server
  # through the service registration instead of spawning a
  # sidecar; the service config carries the same Keychain
  # password the native UI uses, or serve --service would
  # generate a random one and lock the native UI out.
  # Rewrite only when the content differs: the compare
  # is one sudo cmp, the write is a tee + chmod pair.
  if ! printf '{"password":"%s"}' "$OPENCODE_SERVER_PASSWORD" | sudo cmp -s - "$OC_ROOT_HOME/.config/opencode/service.json" 2>/dev/null; then
    printf '{"password":"%s"}' "$OPENCODE_SERVER_PASSWORD" | sudo tee "$OC_ROOT_HOME/.config/opencode/service.json" >/dev/null || { echo "ERROR [server] Couldn't write the server config"; return 1; }
    sudo chmod 600 "$OC_ROOT_HOME/.config/opencode/service.json" || { echo "ERROR [server] Couldn't protect the server config"; return 1; }
  fi

  # Serve runs as root from the termx home directory: full
  # file access for the agent, projects still under
  # /home/termx. Hostname 127.0.0.1: every consumer (vsock
  # bridge, TUI, the curl loop below) reaches the server on
  # loopback.
  #
  # Serve launches through a systemd unit (t8): the unit is
  # enabled, so systemd starts serve during guest boot,
  # before the console login this script runs from — serve
  # init overlaps the boot instead of starting after it
  # (serve-launch to listening measured 5038 ms on device,
  # 2026-12-09). The script keeps the unit and its env file
  # current, starts or restarts the unit when needed, and
  # falls back to the direct launch only if the unit path
  # fails. Restart=on-failure also relaunches a serve that
  # dies mid-session without a guest restart.
  cd "$OC_HOME" || { echo "ERROR [server] cannot enter $OC_HOME"; return 1; }
  OC_SERVE_ENV="$OC_ROOT_HOME/.config/opencode/serve.env"
  OC_SERVE_UNIT="$OC_SYSTEMD_DIR/opencode-serve.service"
  OC_SERVE_CHANGED=0
  OC_SERVE_ENV_CONTENT=$(printf 'HOME=%q\nOPENCODE_SERVER_PASSWORD=%q\nOPENCODE_DISABLE_AUTOUPDATE=1\nOPENCODE_DISABLE_MODELS_FETCH=1\nOPENCODE_CONFIG_CONTENT=%q\n' "$OC_ROOT_HOME" "$OPENCODE_SERVER_PASSWORD" "$OPENCODE_CONFIG_CONTENT")
  if ! printf '%s\n' "$OC_SERVE_ENV_CONTENT" | sudo cmp -s - "$OC_SERVE_ENV" 2>/dev/null; then
    printf '%s\n' "$OC_SERVE_ENV_CONTENT" | sudo tee "$OC_SERVE_ENV" >/dev/null || { echo "ERROR [server] Couldn't write the server environment"; return 1; }
    sudo chmod 600 "$OC_SERVE_ENV" || { echo "ERROR [server] Couldn't protect the server environment"; return 1; }
    OC_SERVE_CHANGED=1
  fi
  OC_SERVE_UNIT_CONTENT=$(cat <<EOF
[Unit]
Description=OpenCode server
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=$OC_HOME
ExecStart=/bin/sh -c 'set -a; . $OC_SERVE_ENV; exec $OC_TOOLS_DIR/opencode serve --service --port 4096 --hostname 127.0.0.1'
Restart=on-failure
RestartSec=2
StandardOutput=append:$OC_SERVE_LOG
StandardError=append:$OC_SERVE_LOG

[Install]
WantedBy=multi-user.target
EOF
)
  if ! printf '%s\n' "$OC_SERVE_UNIT_CONTENT" | sudo cmp -s - "$OC_SERVE_UNIT" 2>/dev/null; then
    printf '%s\n' "$OC_SERVE_UNIT_CONTENT" | sudo tee "$OC_SERVE_UNIT" >/dev/null || { echo "ERROR [server] Couldn't write the server unit"; return 1; }
    sudo systemctl daemon-reload >/dev/null 2>&1 || true
    OC_SERVE_CHANGED=1
  fi
  sudo systemctl enable opencode-serve.service >/dev/null 2>&1 || true
  OC_SERVE_VIA_UNIT=0
  if sudo systemctl is-active --quiet opencode-serve.service 2>/dev/null; then
    if [ "$OC_SERVE_CHANGED" = "1" ]; then
      echo "serve unit config changed; restarting serve"
      sudo systemctl restart opencode-serve.service >/dev/null 2>&1 && OC_SERVE_VIA_UNIT=1
    else
      echo "serve already running (systemd unit, started at guest boot)"
      OC_SERVE_VIA_UNIT=1
    fi
  else
    # A serve from an earlier direct launch (pre-t8 boot or
    # a fallback run) may still hold port 4096; stop it so
    # the unit's serve is the only one.
    if pgrep -f 'opencode serve' >/dev/null 2>&1; then
      sudo pkill -f 'opencode serve' 2>/dev/null || true
      for i in $(seq 20); do
        pgrep -f 'opencode serve' >/dev/null 2>&1 || break
        sleep 0.1
      done
    fi
    sudo systemctl start opencode-serve.service >/dev/null 2>&1 && OC_SERVE_VIA_UNIT=1
  fi
  if [ "$OC_SERVE_VIA_UNIT" != "1" ]; then
    echo "serve unit did not start; launching serve directly"
    nohup sudo env HOME="$OC_ROOT_HOME" OPENCODE_SERVER_PASSWORD="$OPENCODE_SERVER_PASSWORD" OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_MODELS_FETCH=1 OPENCODE_CONFIG_CONTENT="$OPENCODE_CONFIG_CONTENT" opencode serve --service --port 4096 --hostname 127.0.0.1 >"$OC_SERVE_LOG" 2>&1 &
  fi

  # The curl wait loop proves the server answers in the
  # guest; the "server listening" echo is the marker the
  # app's health probe waits for. Poll at 250 ms: the old
  # 2 s granularity added up to 2 s of dead time after
  # the server was already answering.
  for i in $(seq 480); do
    if curl -fs --max-time 2 -u "opencode:$OPENCODE_SERVER_PASSWORD" http://127.0.0.1:4096/api/info >/dev/null 2>&1; then
      echo "server listening"
      OC_BOOT_OK=1
      break
    fi
    sleep 0.25
  done
  timing listening
  ss -ltn 2>/dev/null | grep -q ':4096' && echo "Server on 4096 confirmed" || echo "ERROR [server] Server did not start"
  if [ "$OC_BOOT_OK" = 1 ]; then
    # Serve is up; the apt extras and the tool version
    # report run behind it. The background runs re-invoke
    # this script in their modes so their output lands in
    # the boot log without holding the boot open.
    echo "Extras: installing in background"
    nohup /bin/bash "$OC_SELF" apt-extras >>"$OC_BOOT_LOG" 2>&1 &
    nohup /bin/bash "$OC_SELF" tools-versions >>"$OC_BOOT_LOG" 2>&1 &
  fi
  timing total
}

# Background mode: only the apt extras, never serve.
# Launched by main() after the server is listening.
if [ "${1:-}" = "apt-extras" ]; then
  apt_extras
  exit 0
fi

# Background mode: the tool version report. It used to
# gate the boot at PROGRESS 80; the serve launch and the
# listening check already prove the server binary runs,
# so the versions are a log line, not a gate.
if [ "${1:-}" = "tools-versions" ]; then
  echo "Tools: $("$OC_BIN_DIR/opencode" --version 2>/dev/null) · node $("$OC_BIN_DIR/node" --version 2>/dev/null)"
  exit 0
fi

main 2>&1 | tee -a "$OC_BOOT_LOG"
