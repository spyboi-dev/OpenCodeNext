#!/bin/bash
# OpenCode guest boot: everything that must happen before the
# server answers. The guest image is the plain TermX slim base
# (148 MB); the OpenCode tools live in a bundle this script
# installs into the persistent overlay on first boot:
#
#   1. Tools: receive the bundle (OpenCode + Node + vsock
#      units) from the app over the vsock bridge, verify its
#      SHA-256, extract to /opt/opencode-tools, link the
#      binaries into /usr/local/bin, apt-install the small
#      package set (git, jq, ripgrep, socat, python3), start
#      the vsock proxies, and write the bundle marker. The
#      app downloads the bundle itself and pushes it in, so
#      first boot never depends on guest DNS (2026-12-07:
#      a guest-side curl ran before networking settled, DNS
#      failed, and the boot hung). Later boots see the
#      marker and skip straight to serve, so they work
#      offline.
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
trap 'rc=$?; if [ $rc -ne 0 ] && [ "$OC_BOOT_OK" != 1 ]; then echo "ERROR boot script failed (exit $rc)"; fi' EXIT
set -o pipefail

OC_OLD_HOME="${OC_OLD_HOME:-/home/termux}"
OC_HOME="${OC_HOME:-/home/termx}"
OC_ROOT_HOME="${OC_ROOT_HOME:-/root}"
OC_SERVE_LOG="${OC_SERVE_LOG:-/tmp/opencode-serve.log}"
OC_TOOLS_DIR="${OC_TOOLS_DIR:-/opt/opencode-tools}"
OC_BIN_DIR="${OC_BIN_DIR:-/usr/local/bin}"
OC_SYSTEMD_DIR="${OC_SYSTEMD_DIR:-/etc/systemd/system}"
OC_TMP_DIR="${OC_TMP_DIR:-/tmp}"
OC_BUNDLE_VERSION="${OC_BUNDLE_VERSION:-1}"
OC_BUNDLE_SHA256="${OC_BUNDLE_SHA256:-06ba24c2aa847e017244131764fe4ebeafb0f628a2d3235b4c772726eb382ece}"
OC_BUNDLE_SIZE="${OC_BUNDLE_SIZE:-121046012}"
# Guest TCP port the bundle receiver listens on. The app
# pushes the bundle here through tx-vsock-bridge (vsock
# 5999 -> this port) when it sees the OC-RECV line.
OC_RECV_PORT="${OC_RECV_PORT:-4098}"
# Seconds the network wait allows before apt is attempted
# anyway is none: no network by then is a named failure.
OC_NET_WAIT_SECONDS="${OC_NET_WAIT_SECONDS:-60}"
OC_APT_PACKAGES="${OC_APT_PACKAGES:-git jq ripgrep socat python3}"
OC_AGENTS_VERSION="${OC_AGENTS_VERSION:-2}"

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
link_tools() {
  sudo ln -sf "$OC_TOOLS_DIR/opencode" "$OC_BIN_DIR/opencode" || { echo "ERROR Couldn't link the tools"; return 1; }
  sudo ln -sf "$OC_TOOLS_DIR/node/bin/node" "$OC_BIN_DIR/node" || { echo "ERROR Couldn't link the tools"; return 1; }
  # npm/npx/corepack are relative symlinks inside node/bin
  # (../lib/node_modules/...): link their real targets, or
  # the link resolves against $OC_BIN_DIR and breaks.
  sudo ln -sf "$OC_TOOLS_DIR/node/lib/node_modules/npm/bin/npm-cli.js" "$OC_BIN_DIR/npm" || { echo "ERROR Couldn't link the tools"; return 1; }
  sudo ln -sf "$OC_TOOLS_DIR/node/lib/node_modules/npm/bin/npx-cli.js" "$OC_BIN_DIR/npx" || { echo "ERROR Couldn't link the tools"; return 1; }
  sudo ln -sf "$OC_TOOLS_DIR/node/lib/node_modules/corepack/dist/corepack.js" "$OC_BIN_DIR/corepack" || { echo "ERROR Couldn't link the tools"; return 1; }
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
    echo "ERROR Couldn't download the tools — the guest receiver didn't start. Tap Try Again"
    return 1
  fi
  echo "OC-RECV tools.tar.xz $OC_RECV_PORT"
  echo "PROGRESS 25 Receiving tools"
  local prev=-1 stable=0 size
  for i in $(seq "${OC_RECV_WAIT_TRIES:-120}"); do
    size=$(stat -c %s "$bundle" 2>/dev/null || echo 0)
    if [ -f "$done_file" ] && [ "$size" = "$OC_BUNDLE_SIZE" ]; then
      echo "PROGRESS 35 Verifying tools"
      if echo "$OC_BUNDLE_SHA256  $bundle" | sha256sum -c - >/dev/null 2>&1; then
        kill "$recv_pid" 2>/dev/null
        echo "Tools bundle received ($size bytes, hash verified)"
        return 0
      fi
      kill "$recv_pid" 2>/dev/null
      rm -f "$bundle"
      echo "ERROR The tools download is damaged — tap Try Again"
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
    if [ "$stable" -ge 5 ] || ! kill -0 "$recv_pid" 2>/dev/null; then
      kill "$recv_pid" 2>/dev/null
      echo "ERROR Couldn't download the tools — the guest didn't receive them. Tap Try Again"
      return 1
    fi
    echo "PROGRESS 28 Receiving tools · $((size / 1000000)) MB"
    sleep 2
  done
  kill "$recv_pid" 2>/dev/null
  echo "ERROR Couldn't download the tools — the guest didn't receive them. Tap Try Again"
  return 1
}

# Guest networking settles a few seconds after the login
# prompt (DHCP + the SLiRP resolver). apt is the one
# first-boot step that still needs the guest network, so
# it waits for a default route and a resolving name
# server, bounded, and a network that never comes is a
# named failure — not a hang and not a bare apt error.
wait_for_network() {
  echo "PROGRESS 60 Waiting for network"
  local tries=$((OC_NET_WAIT_SECONDS / 2)) i
  for i in $(seq "$tries"); do
    if ip route show default 2>/dev/null | grep -q . && getent hosts deb.debian.org >/dev/null 2>&1; then
      echo "Network ready"
      return 0
    fi
    sleep 2
  done
  echo "ERROR Couldn't download packages — the guest has no network connection. Check your connection and tap Try Again"
  return 1
}

install_tools() {
  local marker="$OC_TOOLS_DIR/.installed-v$OC_BUNDLE_VERSION"
  if [ -f "$marker" ]; then
    echo "Tools already installed (bundle v$OC_BUNDLE_VERSION)"
    link_tools || return 1
    return 0
  fi
  echo "PROGRESS 15 Installing tools"
  local bundle="$OC_TMP_DIR/tools.tar.xz"
  recv_bundle || return 1
  echo "PROGRESS 50 Extracting tools"
  sudo mkdir -p "$OC_TOOLS_DIR" || { echo "ERROR Couldn't create $OC_TOOLS_DIR"; return 1; }
  if ! sudo tar -xJf "$bundle" -C "$OC_TOOLS_DIR" --strip-components=1; then
    echo "ERROR Couldn't extract the tools"
    return 1
  fi
  rm -f "$bundle"
  link_tools || return 1
  sudo install -m 0644 "$OC_TOOLS_DIR/units/opencode-vsock-proxy.service" "$OC_SYSTEMD_DIR/opencode-vsock-proxy.service" || { echo "ERROR Couldn't install the vsock proxies"; return 1; }
  sudo install -m 0644 "$OC_TOOLS_DIR/units/opencode-vsock-proxy-8000.service" "$OC_SYSTEMD_DIR/opencode-vsock-proxy-8000.service" || { echo "ERROR Couldn't install the vsock proxies"; return 1; }
  wait_for_network || return 1
  echo "PROGRESS 65 Installing packages"
  export DEBIAN_FRONTEND=noninteractive
  local attempt
  local update_ok=0
  for attempt in 1 2; do
    if sudo apt-get update -o Acquire::Queue-Mode=access; then
      update_ok=1
      break
    fi
    echo "Package list attempt $attempt failed"
    sleep 5
  done
  if [ "$update_ok" != 1 ]; then
    echo "ERROR Couldn't download packages — check your connection and tap Try Again"
    return 1
  fi
  local apt_ok=0
  for attempt in 1 2; do
    if sudo apt-get install -o Acquire::Queue-Mode=access -y --no-install-recommends $OC_APT_PACKAGES; then
      apt_ok=1
      break
    fi
    echo "Package install attempt $attempt failed"
    sleep 5
  done
  if [ "$apt_ok" != 1 ]; then
    echo "ERROR Couldn't install packages — check your connection and tap Try Again"
    return 1
  fi
  # The whole vsock bridge depends on socat's VSOCK-LISTEN.
  # Via a file, not a pipe: grep -q closes the pipe on its
  # first match, socat dies on SIGPIPE, and pipefail then
  # fails the check for a socat that has the support.
  socat -hh > "$OC_TMP_DIR/socat-hh.txt" 2>&1 || true
  if ! grep -q "VSOCK-LISTEN" "$OC_TMP_DIR/socat-hh.txt"; then
    echo "ERROR socat has no VSOCK-LISTEN support"
    return 1
  fi
  sudo systemctl daemon-reload
  if ! sudo systemctl enable --now opencode-vsock-proxy.service opencode-vsock-proxy-8000.service tx-vsock-bridge.service; then
    echo "ERROR Couldn't start the vsock proxies"
    return 1
  fi
  echo "PROGRESS 80 Checking tools"
  if ! "$OC_BIN_DIR/opencode" --version >/dev/null 2>&1 || ! "$OC_BIN_DIR/node" --version >/dev/null 2>&1; then
    echo "ERROR Tools installed but do not run"
    return 1
  fi
  echo "Tools: $("$OC_BIN_DIR/opencode" --version 2>/dev/null) · node $("$OC_BIN_DIR/node" --version 2>/dev/null)"
  echo "$OC_BUNDLE_VERSION" | sudo tee "$marker" >/dev/null
  echo "Tools installed (bundle v$OC_BUNDLE_VERSION)"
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
  sudo mkdir -p "$OC_ROOT_HOME/.config/opencode" || { echo "ERROR Couldn't create the OpenCode config folder"; return 1; }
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
EOF
  then
    echo "ERROR Couldn't write the browser recipe"
    return 1
  fi
  echo "Browser recipe installed (v$OC_AGENTS_VERSION)"
}

main() {
  if [ -z "$OPENCODE_SERVER_PASSWORD" ]; then
    echo "ERROR OPENCODE_SERVER_PASSWORD is not set"
    return 1
  fi

  install_tools || return 1
  install_browser_recipe || return 1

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
  sudo mkdir -p "$OC_ROOT_HOME/.config/opencode" "$OC_ROOT_HOME/.local/share/opencode" "$OC_ROOT_HOME/.local/state/opencode" || { echo "ERROR Couldn't create the OpenCode config folders"; return 1; }
  sudo chmod 711 "$OC_ROOT_HOME" || { echo "ERROR Couldn't open the OpenCode config folders"; return 1; }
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
  export OPENCODE_CONFIG_CONTENT='{"update":"disable","share":"disabled","formatter":false,"lsp":false,"warming":false,"providers":{"opencode":{"settings":{"chunkTimeout":300000,"headerTimeout":120000,"timeout":600000}}},"watcher":{"ignore":["node_modules",".git","dist","build","target",".next",".cache","__pycache__",".venv","venv"]}}'
  sudo sysctl -w net.ipv4.tcp_keepalive_time=60 net.ipv4.tcp_keepalive_intvl=15 net.ipv4.tcp_keepalive_probes=4 >/dev/null 2>&1 || true
  echo "PROGRESS 90 Starting server"

  # The service config lives with the root config; sudo tee
  # writes it without the password ever being typed
  # literally (it rides the environment variable). Serve
  # runs in --service mode so clients find our server
  # through the service registration instead of spawning a
  # sidecar; the service config carries the same Keychain
  # password the native UI uses, or serve --service would
  # generate a random one and lock the native UI out.
  printf '{"password":"%s"}' "$OPENCODE_SERVER_PASSWORD" | sudo tee "$OC_ROOT_HOME/.config/opencode/service.json" >/dev/null || { echo "ERROR Couldn't write the server config"; return 1; }
  sudo chmod 600 "$OC_ROOT_HOME/.config/opencode/service.json" || { echo "ERROR Couldn't protect the server config"; return 1; }

  # Serve runs as root from the termx home directory: full
  # file access for the agent, projects still under
  # /home/termx. sudo strips the environment, so every
  # tuning variable is passed explicitly. Hostname
  # 127.0.0.1: every consumer (vsock bridge, TUI, the curl
  # loop below) reaches the server on loopback.
  cd "$OC_HOME" || { echo "ERROR cannot enter $OC_HOME"; return 1; }
  # A Try Again after a failed boot re-runs this script on
  # a guest whose earlier serve may still hold port 4096;
  # stop it first so the launch below is the only serve.
  sudo pkill -f 'opencode serve' 2>/dev/null && sleep 1 || true
  nohup sudo env HOME="$OC_ROOT_HOME" OPENCODE_SERVER_PASSWORD="$OPENCODE_SERVER_PASSWORD" OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_MODELS_FETCH=1 OPENCODE_CONFIG_CONTENT="$OPENCODE_CONFIG_CONTENT" opencode serve --service --port 4096 --hostname 127.0.0.1 >"$OC_SERVE_LOG" 2>&1 &

  # The curl wait loop proves the server answers in the
  # guest; the "server listening" echo is the marker the
  # app's health probe waits for.
  for i in $(seq 60); do
    if curl -fs -u "opencode:$OPENCODE_SERVER_PASSWORD" http://127.0.0.1:4096/api/info >/dev/null 2>&1; then
      echo "server listening"
      OC_BOOT_OK=1
      break
    fi
    sleep 2
  done
  ss -ltn 2>/dev/null | grep -q ':4096' && echo "Server on 4096 confirmed" || echo "ERROR Server did not start"
}

main 2>&1 | tee -a "$OC_BOOT_LOG"
