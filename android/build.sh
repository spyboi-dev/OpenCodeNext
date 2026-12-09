#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_TYPE="${BUILD_TYPE:-debug}"
INSTALL="${INSTALL:-1}"

if [[ -z "${JAVA_HOME:-}" && -d "${PREFIX:-}/lib/jvm/java-17-openjdk" ]]; then
  export JAVA_HOME="$PREFIX/lib/jvm/java-17-openjdk"
fi
if [[ -n "${JAVA_HOME:-}" ]]; then
  export PATH="$JAVA_HOME/bin:$PATH"
fi
export ANDROID_HOME="${ANDROID_HOME:-$HOME/.android-sdk}"
export ANDROID_SDK_ROOT="${ANDROID_SDK_ROOT:-$ANDROID_HOME}"
export GRADLE_USER_HOME="${GRADLE_USER_HOME:-$HOME/.gradle}"
export TMPDIR="${TMPDIR:-${PREFIX:-/tmp}/tmp}"
mkdir -p "$TMPDIR"

JAVA_FLAGS="-Duser.home=$HOME -Djava.io.tmpdir=$TMPDIR -Djava.net.preferIPv4Stack=true"
if [[ -n "${PREFIX:-}" && -f "$PREFIX/etc/tls/certs/java/cacerts" ]]; then
  JAVA_FLAGS="$JAVA_FLAGS -Djavax.net.ssl.trustStore=$PREFIX/etc/tls/certs/java/cacerts -Djavax.net.ssl.trustStorePassword=changeit"
fi
export JAVA_OPTS="${JAVA_OPTS:-$JAVA_FLAGS}"

cd "$SCRIPT_DIR"

if [[ ! -f "$SCRIPT_DIR/app/src/main/assets/engine/opencode" ]]; then
  bash "$SCRIPT_DIR/scripts/fetch-engine.sh"
fi

GRADLE_ARGS=(
  --no-daemon
  --console=plain
  "-Dorg.gradle.jvmargs=-Xmx2g -XX:+UseParallelGC -Dfile.encoding=UTF-8 $JAVA_FLAGS"
  "-Dkotlin.daemon.jvmargs=-Xmx1536m $JAVA_FLAGS"
)
if [[ -n "${PREFIX:-}" && -x "$PREFIX/bin/aapt2" ]]; then
  GRADLE_ARGS+=("-Pandroid.aapt2FromMavenOverride=$PREFIX/bin/aapt2")
elif command -v aapt2 >/dev/null 2>&1; then
  GRADLE_ARGS+=("-Pandroid.aapt2FromMavenOverride=$(command -v aapt2)")
fi

if [[ "$BUILD_TYPE" == "release" ]]; then
  GRADLE_TASK=":app:assembleRelease"
  APK_PATH="$SCRIPT_DIR/app/build/outputs/apk/release/app-release-unsigned.apk"
  PKG_ID="ai.opencode.mobilecode"
else
  GRADLE_TASK=":app:assembleDebug"
  APK_PATH="$SCRIPT_DIR/app/build/outputs/apk/debug/app-debug.apk"
  PKG_ID="ai.opencode.mobilecode.debug"
fi

CACHED_GRADLE="$(find "$GRADLE_USER_HOME/wrapper/dists" -maxdepth 6 -type f -path '*/bin/gradle' 2>/dev/null | head -n 1 || true)"
if [[ -n "$CACHED_GRADLE" && -f "$CACHED_GRADLE" ]]; then
  sh "$CACHED_GRADLE" "$GRADLE_TASK" "${GRADLE_ARGS[@]}"
else
  bash ./gradlew "$GRADLE_TASK" "${GRADLE_ARGS[@]}"
fi

echo "[OK] Built APK: $APK_PATH ($(stat -c%s "$APK_PATH" 2>/dev/null || wc -c <"$APK_PATH") bytes)"

if [[ "$INSTALL" == "1" && "$BUILD_TYPE" == "debug" ]]; then
  if command -v adb >/dev/null 2>&1 && adb get-state >/dev/null 2>&1; then
    echo "[*] Installing APK via adb..."
    adb install -r "$APK_PATH"
    adb shell am start -n "$PKG_ID/ai.opencode.app.MainActivity"
  elif command -v su >/dev/null 2>&1; then
    echo "[*] Installing APK locally via root shell..."
    su -c "am force-stop $PKG_ID; pkill -f '[p]ort 41298' 2>/dev/null || true"
    if ! su -c "pm install -r '$APK_PATH'" 2>/dev/null; then
      su -c "pm uninstall $PKG_ID" || true
      su -c "pm install -r '$APK_PATH'"
    fi
    su -c "appops set $PKG_ID MANAGE_EXTERNAL_STORAGE allow" || true
    su -c "pm grant $PKG_ID android.permission.POST_NOTIFICATIONS" || true
    su -c "am start -n $PKG_ID/ai.opencode.app.MainActivity"
  fi
fi
