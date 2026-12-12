#!/usr/bin/env bash
# Installs the one XcodeGen release that ci.yml, screenshots.yml and
# testflight.yml generate the project with, so a new Homebrew bottle cannot
# change the project between two runs of the same commit. The release zip
# holds a universal binary and its SettingPresets; the SHA-256 is the digest
# GitHub lists for that asset.
#
# Owner: the repo owner. To move to a new release, set VERSION and SHA256
# from `gh api repos/yonaskolb/XcodeGen/releases/tags/<version>` (the
# xcodegen.zip asset's digest) and let ci.yml and a full screenshot run pass.
set -euo pipefail

VERSION=2.48.0
SHA256=620c9f0dc10849f94728ab5df52d225ebab8187439dd6fee1925e59e80dff892

DEST="${RUNNER_TEMP:?run on a GitHub runner}/xcodegen-$VERSION"
curl -fsSL --retry 3 -o "$DEST.zip" \
  "https://github.com/yonaskolb/XcodeGen/releases/download/$VERSION/xcodegen.zip"
echo "$SHA256  $DEST.zip" | shasum -a 256 -c -
unzip -q "$DEST.zip" -d "$DEST"
echo "$DEST/xcodegen/bin" >> "$GITHUB_PATH"
"$DEST/xcodegen/bin/xcodegen" --version
