#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/.build/rust"
export MACOSX_DEPLOYMENT_TARGET=13.0

if command -v cargo >/dev/null; then
  CARGO=(cargo)
else
  CARGO=()
  for CANDIDATE in "$HOME"/.rustup/toolchains/stable-*/bin/cargo; do
    if [[ -x "$CANDIDATE" ]]; then
      CARGO=("$CANDIDATE")
      export PATH="$(dirname "$CANDIDATE"):$PATH"
      break
    fi
  done
  if [[ ${#CARGO[@]} -eq 0 ]]; then
    echo "A Rust toolchain with Cargo is required to build Apple Music Lyrics." >&2
    exit 1
  fi
fi

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  TARGETS=(aarch64-apple-darwin x86_64-apple-darwin)
else
  case "$(uname -m)" in
    arm64) TARGETS=(aarch64-apple-darwin) ;;
    x86_64) TARGETS=(x86_64-apple-darwin) ;;
    *) echo "Unsupported Mac architecture." >&2; exit 1 ;;
  esac
fi

LIBRARIES=()
for TARGET in "${TARGETS[@]}"; do
  "${CARGO[@]}" build --manifest-path "$ROOT/Backend/Cargo.toml" --locked --release --target-dir "$OUT" --target "$TARGET"
  LIBRARIES+=("$OUT/$TARGET/release/liblyrics_backend.a")
done

# Publish the archive atomically so the linker never sees a partial build.
ARCHIVE="$OUT/liblyrics_backend.a"
if [[ "${#LIBRARIES[@]}" == "1" ]] && [[ -f "$ARCHIVE" ]] && cmp -s "${LIBRARIES[0]}" "$ARCHIVE"; then
  exit 0
fi
CANDIDATE="$(mktemp "$OUT/liblyrics_backend.XXXXXXXX")"
if [[ "${#LIBRARIES[@]}" == "1" ]]; then
  cp "${LIBRARIES[0]}" "$CANDIDATE"
else
  /usr/bin/lipo -create "${LIBRARIES[@]}" -output "$CANDIDATE"
fi
mv -f "$CANDIDATE" "$ARCHIVE"
