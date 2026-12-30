#!/usr/bin/env bash
set -euo pipefail

TARGET_OS="${1:-$(go env GOOS)}"
TARGET_ARCH="${2:-$(go env GOARCH)}"
TARGET_ARM="${3:-}"
CGO_FLAG=0
BUILD_CC=""

if [[ "$TARGET_OS" == "android" ]]; then
  CGO_FLAG=1
  if [[ -n "${CC:-}" ]]; then
    BUILD_CC="$CC"
  else
    NDK="${ANDROID_NDK_LATEST_HOME:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}}"
    case "$TARGET_ARCH" in
      arm64) TRIPLE="aarch64-linux-android21-clang" ;;
      arm)   TRIPLE="armv7a-linux-androideabi21-clang" ;;
      amd64) TRIPLE="x86_64-linux-android21-clang" ;;
      *)     echo "Unsupported Android arch: $TARGET_ARCH" >&2; exit 1 ;;
    esac
    BUILD_CC="$(ls -1 "$NDK"/toolchains/llvm/prebuilt/*/bin/"$TRIPLE" 2>/dev/null | head -n 1 || true)"
  fi
  if [[ ! -x "$BUILD_CC" ]]; then
    echo "Error: Android NDK compiler not found. Set ANDROID_NDK_HOME or CC." >&2
    exit 1
  fi
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="$ROOT_DIR/engine/src"
OUT_DIR="$ROOT_DIR/engine"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clouddrive-build.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

cp -R "$SRC_DIR" "$TMP_DIR/src"

echo "==> Target: ${TARGET_OS}/${TARGET_ARCH}${TARGET_ARM:+ (GOARM=${TARGET_ARM})}"

echo "==> Building clouddrive-pan (Baidu Netdisk helper)..."
mkdir -p "$TMP_DIR/src/pan"
curl -fLsS https://codeload.github.com/qwerprog/pan-tools/tar.gz/6489ff4d2eb320aa87909901277f2622647ffeac -o "$TMP_DIR/src/pan.tar.gz"
echo "37a377cfcfcc904c4c6af814257fce9a97c92dcb9306390987ef7ff9d5380f60  $TMP_DIR/src/pan.tar.gz" | (command -v sha256sum >/dev/null && sha256sum -c - || shasum -a 256 -c -)
tar -xzf "$TMP_DIR/src/pan.tar.gz" -C "$TMP_DIR/src/pan" --strip-components 1
mkdir -p "$TMP_DIR/src/pan/cmd/clouddrive"
cp "$TMP_DIR/src/main.go" "$TMP_DIR/src/main_test.go" "$TMP_DIR/src/pan/cmd/clouddrive/"
(
  cd "$TMP_DIR/src/pan"
  patch -p1 < ../direct.patch
  if [[ "$TARGET_OS" == "$(go env GOOS)" && "$TARGET_ARCH" == "$(go env GOARCH)" ]]; then
    CGO_ENABLED=0 go test -trimpath -mod=readonly ./cmd/clouddrive
  fi
  CGO_ENABLED="$CGO_FLAG" CC="$BUILD_CC" GOOS="$TARGET_OS" GOARCH="$TARGET_ARCH" GOARM="$TARGET_ARM" \
    go build -trimpath -mod=readonly -ldflags='-s -w' -o "$OUT_DIR/clouddrive-pan" ./cmd/clouddrive
)

echo "==> Building clouddrive-drives (Dropbox / Google Drive / OneDrive helper)..."
go mod download github.com/rclone/rclone@v1.76.1
cp -R "$(go env GOMODCACHE)/github.com/rclone/rclone@v1.76.1" "$TMP_DIR/src/rc-upstream"
chmod -R u+w "$TMP_DIR/src/rc-upstream"
(
  cd "$TMP_DIR/src/rc-upstream"
  patch -p1 < ../drives/dropbox.patch
  patch -p1 < ../drives/accounts.patch
)
(
  cd "$TMP_DIR/src/drives"
  if [[ "$TARGET_OS" == "$(go env GOOS)" && "$TARGET_ARCH" == "$(go env GOARCH)" ]]; then
    CGO_ENABLED=0 go test -mod=readonly -trimpath .
  fi
  CGO_ENABLED="$CGO_FLAG" CC="$BUILD_CC" GOOS="$TARGET_OS" GOARCH="$TARGET_ARCH" GOARM="$TARGET_ARM" \
    go build -mod=readonly -trimpath -ldflags='-s -w' -o "$OUT_DIR/clouddrive-drives" .
)

chmod +x "$OUT_DIR/clouddrive-pan" "$OUT_DIR/clouddrive-drives"
echo "==> Done! Built helpers in $OUT_DIR"
