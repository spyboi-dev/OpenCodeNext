#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ASSETS_DIR="$ROOT_DIR/app/src/main/assets"
ENGINE_DIR="$ASSETS_DIR/engine"
JNILIBS_DIR="$ROOT_DIR/app/src/main/jniLibs/arm64-v8a"

REPO="${OPENCODE_ENGINE_REPO:-spyboi-dev/OpenCodeNext}"
TAG="${OPENCODE_ENGINE_TAG:-android-engine-v2.5.1}"
ASSET_NAME="opencode-engine-aarch64.tar.gz"
EXPECTED_SHA256="cd340feb6ec35e9ccabc26fba681fd6623322f98ade7279ae4cd169ec61b6750"
URL="${OPENCODE_ENGINE_URL:-https://github.com/$REPO/releases/download/$TAG/$ASSET_NAME}"
ENGINE_VERSION="${TAG#android-engine-v}"

if [[ -f "$JNILIBS_DIR/libopencode.so" && -f "$ENGINE_DIR/engine-libs.txt" ]]; then
  echo "[OK] Bundled engine payload already staged (jniLibs + assets/engine)"
  exit 0
fi

TMP_FILE="$(mktemp -t opencode-engine.XXXXXX.tar.gz)"
TMP_DIR="$(mktemp -d -t opencode-engine.XXXXXX)"
cleanup() { rm -f "$TMP_FILE"; rm -rf "$TMP_DIR"; }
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

echo "[*] Extracting engine bundle ..."
if tar -xzf "$TMP_FILE" -C "$TMP_DIR" 2>/dev/null; then
  true
elif command -v python3 >/dev/null 2>&1; then
  python3 -c 'import tarfile,sys; tarfile.open(sys.argv[1],"r:gz").extractall(sys.argv[2])' "$TMP_FILE" "$TMP_DIR"
else
  echo "[ERR] Failed to extract $TMP_FILE" >&2
  exit 1
fi

SRC_DIR="$TMP_DIR/engine"
if [[ ! -f "$SRC_DIR/opencode" || ! -f "$SRC_DIR/lib/ld-linux-aarch64.so.1" ]]; then
  echo "[ERR] Engine bundle layout unexpected: $SRC_DIR/opencode or lib/ld-linux-aarch64.so.1 missing" >&2
  exit 1
fi

# Executable payload ships as native libraries so it lands in nativeLibraryDir,
# where Android allows exec; app data files are not executable on strict devices.
# Library files keep their SONAME as the symlink name the loader searches for.
mkdir -p "$JNILIBS_DIR" "$ENGINE_DIR"
find "$JNILIBS_DIR" -maxdepth 1 -name '*.so' -delete
find "$ENGINE_DIR" -maxdepth 1 -type f ! -name '.gitkeep' -delete
rm -rf "$ENGINE_DIR/lib"

cp "$SRC_DIR/opencode" "$JNILIBS_DIR/libopencode.so"
cp "$SRC_DIR/rg" "$JNILIBS_DIR/librg.so"

MANIFEST="$ENGINE_DIR/engine-libs.txt"
{
  echo "version $ENGINE_VERSION"
  for lib in "$SRC_DIR"/lib/*; do
    name="$(basename "$lib")"
    case "$name" in
      *.so.*)
        base="${name%%.so.*}"
        libfile="lib${base#lib}.so"
        ;;
      *.so)
        # Plain duplicates of versioned libraries (libc.so next to libc.so.6) share a SONAME; skip them.
        if compgen -G "$SRC_DIR/lib/${name}.*" >/dev/null; then
          continue
        fi
        libfile="$name"
        ;;
      *)
        continue
        ;;
    esac
    cp "$lib" "$JNILIBS_DIR/$libfile"
    echo "$name $libfile"
  done
} > "$MANIFEST"

# Non-executable data stays in assets and is copied to filesDir at runtime.
cp "$SRC_DIR/ca-certificates.crt" "$ENGINE_DIR/ca-certificates.crt"

chmod +x "$JNILIBS_DIR"/*.so
echo "[OK] Engine $ENGINE_VERSION staged: $(ls "$JNILIBS_DIR" | wc -l | tr -d ' ') native libraries, data in $ENGINE_DIR"
cat "$MANIFEST"
