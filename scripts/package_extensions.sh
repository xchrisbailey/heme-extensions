#!/usr/bin/env bash
# Packs the built Blood extensions into dist/, one archive each, with checksums.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

# Keeps macOS metadata files out of the archives.
export COPYFILE_DISABLE=1
rm -rf dist
mkdir dist
for package in extensions/*/package.blood; do
  id="$(basename "$(dirname "$package")")"
  tar -czf "dist/${id}-macos-arm64.tar.gz" --exclude .blood -C extensions "$id"
done
cd dist
shasum -a 256 ./*.tar.gz | sed 's|  \./|  |' | tee SHA256SUMS.txt