#!/usr/bin/env bash
# Builds the release zip from the last commit. usage: tools/package.sh 0.9.0
set -euo pipefail
cd "$(dirname "$0")/.."
version=${1:?version}
mkdir -p dist
git archive --format=zip -o "dist/DynamicBattleCamera-$version.zip" HEAD x64
echo "dist/DynamicBattleCamera-$version.zip"
