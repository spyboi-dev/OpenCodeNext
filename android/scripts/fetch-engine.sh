#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS_DIR="$ROOT_DIR/app/src/main/assets"
ENGINE_DIR="$ASSETS_DIR/engine"

REPO="${OPENCODE_ENGINE_REPO:-spyboi-dev/OpenCodeNext}"
TAG="${OPENCODE_ENGINE_TAG:-android-engine-v0.1.0}"
ASSET_NAME="opencode-engine-aarch64.tar.gz"
EXPECTED_SHA256="a30ed786fdacce076e9af693c66c46c9bfc09be9a9d39bd303d8379cd4cc6c8d"
URL="${OPENCODE_ENGINE_URL:-https://github.com/$REPO/releases/download/$TAG/$ASSET_NAME}"

if [[ -f "$ENGINE_DIR/opencode" && -f "$ENGINE_DIR/lib/ld-linux-aarch64.so.1" ]]; then
  echo "[OK] Bundled engine assets already present in $ENGINE_DIR"
  exit 0
fi

TMP_FILE="$(mktemp -t opencode-engine.XXXXXX.tar.gz)"
cleanup() { rm -f "$TMP_FILE"; }
trap cleanup EXIT

echo "[*] Downloading $URL ..."
if command -v curl >/dev/null 2>&1; then
  curl -fL --retry 3 --output "$TMP_FILE" "$URL"
elif command -v wget >/dev/null 2>&1; then
  wget -O "$TMP_FILE" "$URL"
else
  echo "[ERR] curl or wget is required to download $ASSET_NAME" >&2
  exit 1
fi

ACTUAL_SHA256=""
if command -v sha256sum >/dev/null 2>&1; then
  ACTUAL_SHA256="$(sha256sum "$TMP_FILE" | awk '{print $1}')"
elif command -v shasum >/dev/null 2>&1; then
  ACTUAL_SHA256="$(shasum -a 256 "$TMP_FILE" | awk '{print $1}')"
elif command -v python3 >/dev/null 2>&1; then
  ACTUAL_SHA256="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$TMP_FILE")"
fi

if [[ -n "$ACTUAL_SHA256" && "$ACTUAL_SHA256" != "$EXPECTED_SHA256" ]]; then
  echo "[ERR] SHA-256 mismatch for $ASSET_NAME: expected $EXPECTED_SHA256, got $ACTUAL_SHA256" >&2
  exit 1
fi

mkdir -p "$ASSETS_DIR"
echo "[*] Extracting engine bundle into $ASSETS_DIR ..."
if tar -xzf "$TMP_FILE" -C "$ASSETS_DIR" 2>/dev/null; then
  true
elif command -v python3 >/dev/null 2>&1; then
  python3 -c 'import tarfile,sys; tarfile.open(sys.argv[1],"r:gz").extractall(sys.argv[2])' "$TMP_FILE" "$ASSETS_DIR"
else
  echo "[ERR] Failed to extract $TMP_FILE" >&2
  exit 1
fi

chmod +x "$ENGINE_DIR/opencode" "$ENGINE_DIR/rg" "$ENGINE_DIR/lib/"* 2>/dev/null || true
echo "[OK] Engine bundle ready in $ENGINE_DIR"
