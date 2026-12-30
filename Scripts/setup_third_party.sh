#!/usr/bin/env bash
# Fetches and builds llama.cpp into third_party/llama.cpp (not committed; see
# .gitignore). PeekTranCore's local-model backend links the resulting dylibs
# in-process, so `swift build` needs this to have run once. The pinned commit
# is the one OmniVoice's HY-MT1.5 integration was validated against; HY-MT3
# (same `hunyuan-dense` architecture) was verified to load and translate with it.
#
# Usage: Scripts/setup_third_party.sh [--force]
#   --force   re-run cmake --build even if libllama.dylib already exists
set -euo pipefail

LLAMACPP_COMMIT="a02c7f58c1c335f5375bf81f174b9a58cce939af"

FORCE=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    *) echo "error: unknown argument: $arg" >&2; exit 1 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
DIR="$ROOT_DIR/third_party/llama.cpp"
BUILD_DIR="$DIR/build"
LIB="$BUILD_DIR/bin/libllama.dylib"

for cmd in git cmake; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "error: '$cmd' not found on PATH (brew install $cmd)" >&2; exit 1; }
done

mkdir -p "$ROOT_DIR/third_party"
if [ -d "$DIR/.git" ]; then
  current="$(git -C "$DIR" rev-parse HEAD)"
  if [ "$current" != "$LLAMACPP_COMMIT" ]; then
    echo "warning: $DIR is at $current, not the pinned $LLAMACPP_COMMIT; leaving it as-is" >&2
  fi
else
  echo "==> fetching llama.cpp @ $LLAMACPP_COMMIT"
  git init -q "$DIR"
  git -C "$DIR" remote add origin https://github.com/ggml-org/llama.cpp.git
  git -C "$DIR" fetch --depth 1 origin "$LLAMACPP_COMMIT"
  git -C "$DIR" checkout -q FETCH_HEAD
fi

if [ "$FORCE" -eq 1 ] || [ ! -f "$LIB" ]; then
  echo "==> building llama.cpp ($BUILD_DIR)"
  # Metal on; no OpenMP/CURL/examples — only the `llama` library is needed.
  cmake -S "$DIR" -B "$BUILD_DIR" -DCMAKE_BUILD_TYPE=Release -DGGML_METAL=ON \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 \
    -DGGML_METAL_EMBED_LIBRARY=ON -DLLAMA_CURL=OFF -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_TOOLS=OFF
  cmake --build "$BUILD_DIR" --target llama --parallel "$(sysctl -n hw.logicalcpu)"
else
  echo "==> llama.cpp already built: $LIB (use --force to rebuild)"
fi
echo "==> done"
