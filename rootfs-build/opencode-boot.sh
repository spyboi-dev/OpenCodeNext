#!/bin/bash
# OpenCode guest boot: everything that must happen before the
# server answers — home migration, config migration, the
# service config, and the serve launch with its listening
# check. This ships in the guest image at
# /usr/local/bin/opencode-boot.sh and the app invokes it with
# one short typed line, because typed multi-line scripts lose
# whole groups on the serial console while the shell is busy
# (device logs 2026-12-06: the mkdir/config group and the
# serve launch were swallowed, so the server never started).
#
# The server password arrives in OPENCODE_SERVER_PASSWORD,
# exported by the app with echo off; it is never typed here.
# Output goes to the console (the app watches for the
# "server listening" and PROGRESS markers) and to
# /tmp/opencode-boot.log, so a failed boot names its step.
#
# The OC_* roots default to the real guest paths; the image
# build's fixture test overrides them to run this exact
# script against a scratch tree.
# SPDX-License-Identifier: GPL-2.0-or-later

OC_OLD_HOME="${OC_OLD_HOME:-/home/termux}"
OC_HOME="${OC_HOME:-/home/termx}"
OC_ROOT_HOME="${OC_ROOT_HOME:-/root}"
OC_BOOT_LOG="${OC_BOOT_LOG:-/tmp/opencode-boot.log}"
OC_SERVE_LOG="${OC_SERVE_LOG:-/tmp/opencode-serve.log}"

main() {
  echo "OC-BOOTSTRAP-START"
  if [ -z "$OPENCODE_SERVER_PASSWORD" ]; then
    echo "ERROR OPENCODE_SERVER_PASSWORD is not set"
    return 1
  fi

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
  sudo mkdir -p "$OC_ROOT_HOME/.config/opencode" "$OC_ROOT_HOME/.local/share/opencode" "$OC_ROOT_HOME/.local/state/opencode"
  sudo chmod 711 "$OC_ROOT_HOME"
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
  export OPENCODE_CONFIG_CONTENT='{"update":"disable","share":"disabled","formatter":false,"lsp":false,"warming":false,"watcher":{"ignore":["node_modules",".git","dist","build","target",".next",".cache","__pycache__",".venv","venv"]}}'
  echo "PROGRESS 90 Starting server"

  # The service config lives with the root config; sudo tee
  # writes it without the password ever being typed
  # literally (it rides the environment variable). Serve
  # runs in --service mode so clients find our server
  # through the service registration instead of spawning a
  # sidecar; the service config carries the same Keychain
  # password the native UI uses, or serve --service would
  # generate a random one and lock the native UI out.
  printf '{"password":"%s"}' "$OPENCODE_SERVER_PASSWORD" | sudo tee "$OC_ROOT_HOME/.config/opencode/service.json" >/dev/null
  sudo chmod 600 "$OC_ROOT_HOME/.config/opencode/service.json"

  # Serve runs as root from the termx home directory: full
  # file access for the agent, projects still under
  # /home/termx. sudo strips the environment, so every
  # tuning variable is passed explicitly. Hostname
  # 127.0.0.1: every consumer (vsock bridge, TUI, the curl
  # loop below) reaches the server on loopback.
  cd "$OC_HOME" || { echo "ERROR cannot enter $OC_HOME"; return 1; }
  nohup sudo env HOME="$OC_ROOT_HOME" OPENCODE_SERVER_PASSWORD="$OPENCODE_SERVER_PASSWORD" OPENCODE_DISABLE_AUTOUPDATE=1 OPENCODE_DISABLE_MODELS_FETCH=1 OPENCODE_CONFIG_CONTENT="$OPENCODE_CONFIG_CONTENT" opencode serve --service --port 4096 --hostname 127.0.0.1 >"$OC_SERVE_LOG" 2>&1 &

  # The curl wait loop proves the server answers in the
  # guest; the "server listening" echo is the marker the
  # app's health probe waits for.
  for i in $(seq 60); do
    if curl -fs -u "opencode:$OPENCODE_SERVER_PASSWORD" http://127.0.0.1:4096/api/info >/dev/null 2>&1; then
      echo "server listening"
      break
    fi
    sleep 2
  done
  ss -ltn 2>/dev/null | grep -q ':4096' && echo "Server on 4096 confirmed" || echo "ERROR Server did not start"
}

set -o pipefail
main 2>&1 | tee -a "$OC_BOOT_LOG"
