#!/usr/bin/env bash
# Installs the pinned Blood and Heme that CI builds and tests extensions with.
set -euo pipefail

BLOOD_VERSION=0.0.25
BLOOD_SHA256=d480f13c805a11a829297fd5dcc9cb0cef71fbcbbacae87725dd3edaabdbe566
HEME_VERSION=0.3.4
HEME_SHA256=9b3f73bbf2beae17d9b081c699a21073e3c36ffbc4755366631a70fa3811add8

fetch() {
  curl -fsSL --retry 3 "$1" -o "$2"
  echo "$3  $2" | shasum -a 256 -c -
}

cd "$RUNNER_TEMP"
fetch "https://github.com/anomalyco/blood/releases/download/v${BLOOD_VERSION}/blood-${BLOOD_VERSION}-macos-arm64.tar.gz" blood.tar.gz "$BLOOD_SHA256"
fetch "https://github.com/xchrisbailey/heme/releases/download/v${HEME_VERSION}/Heme-${HEME_VERSION}-arm64.zip" heme.zip "$HEME_SHA256"
mkdir blood heme
tar -xzf blood.tar.gz -C blood
ditto -x -k heme.zip heme
echo "$RUNNER_TEMP/blood" >> "$GITHUB_PATH"
echo "HEME_BIN=$RUNNER_TEMP/heme/Heme.app/Contents/MacOS/heme" >> "$GITHUB_ENV"