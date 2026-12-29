#!/usr/bin/env bash
# Copies the mod into the game. Your own DynamicBattleCamera.json is never touched; the shipped presets are replaced.
# usage: tools/deploy.sh "path/to/FINAL FANTASY XII THE ZODIAC AGE" [--remove]
set -euo pipefail
game=${1:?path to the game folder}
scripts="$game/x64/scripts"
[ -f "$game/x64/FFXII_TZA.exe" ] || { echo "No FFXII_TZA.exe in $game/x64" >&2; exit 1; }
src="$(cd "$(dirname "$0")/.." && pwd)/x64/scripts"
rm -f "$scripts/DynamicBattleCamera.lua" "$scripts/config/DynamicBattleCamera.example.json"
rm -rf "$scripts/dynamic_battle_camera"
for preset in "$src/config/DynamicBattleCamera/"*.json; do rm -f "$scripts/config/DynamicBattleCamera/$(basename "$preset")"; done
if [ "${2:-}" = --remove ]; then echo "Removed."; exit; fi
mkdir -p "$scripts/config/DynamicBattleCamera"
cp -r "$src/DynamicBattleCamera.lua" "$src/dynamic_battle_camera" "$scripts/"
cp "$src/config/DynamicBattleCamera.example.json" "$scripts/config/"
cp "$src/config/DynamicBattleCamera/"*.json "$scripts/config/DynamicBattleCamera/"
echo "Deployed to $scripts"
