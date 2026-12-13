#!/usr/bin/env bash
# Installs the XcodeGen release pinned in .github/macos.env (XCODEGEN_VERSION,
# XCODEGEN_SHA256) and puts it on PATH for the later steps. The pin keeps the
# tool in the input key (scripts/ci/engine_only.py): a pass that vouches for
# a tree ran the same XcodeGen. Fails on a missing pin, a wrong checksum or a
# binary that reports another version.
set -euo pipefail

set -a
# shellcheck source=/dev/null
. "$(dirname "$0")/../../.github/macos.env"
set +a

VERSION="${XCODEGEN_VERSION:?set XCODEGEN_VERSION in .github/macos.env}"
SUM="${XCODEGEN_SHA256:?set XCODEGEN_SHA256 in .github/macos.env}"
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]] || { echo "::error::Bad XCODEGEN_VERSION: $VERSION"; exit 1; }
[[ "$SUM" =~ ^[0-9a-f]{64}$ ]] || { echo "::error::Bad XCODEGEN_SHA256"; exit 1; }

DIR=$(mktemp -d "${RUNNER_TEMP:?}/xcodegen.XXXXXX")
curl -fsSL --retry 3 -o "$DIR/xcodegen.zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
echo "$SUM  $DIR/xcodegen.zip" | shasum -a 256 -c -
unzip -q "$DIR/xcodegen.zip" -d "$DIR"

BIN="$DIR/xcodegen/bin"
ACTUAL=$("$BIN/xcodegen" --version)
if [ "$ACTUAL" != "Version: $VERSION" ]; then
  echo "::error::XcodeGen reports '$ACTUAL'; .github/macos.env pins $VERSION."
  exit 1
fi
echo "$ACTUAL"
echo "$BIN" >> "$GITHUB_PATH"
