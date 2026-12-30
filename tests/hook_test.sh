#!/usr/bin/env bash
# Assembles the hooks with the loader's assembler and runs them against the real game code.
# usage: ASMTK=dir LUA=lua5.4 tests/hook_test.sh path/to/FFXII_TZA.exe
# ASMTK holds asmjit/ and asmtk/ checkouts and their build/ output.
set -euo pipefail
cd "$(dirname "$0")/.."
exe=${1:?path to FFXII_TZA.exe}
: "${ASMTK:?folder with asmjit, asmtk and build}"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
g++ -std=c++20 -w -DASMTK_STATIC -I"$ASMTK/asmjit" -I"$ASMTK/asmtk/src" -o "$out/assemble" tests/assemble.cpp \
  "$ASMTK/build/libasmtk.a" -L"$ASMTK/build/asmjit" -lasmjit -Wl,-rpath,"$ASMTK/build/asmjit" &
gcc -O1 -Wall -fPIE -pie -o "$out/harness" tests/hook_harness.c -lm &
wait %1; wait %2
LUA_PATH="x64/scripts/?.lua" "${LUA:-lua}" -e 'io.write(require("dynamic_battle_camera.game.camera_port").stub)' > "$out/stub.s"
labels=$("$out/assemble" 10000000 "$out/stub.bin" dbc_hook dbc_gameplay dbc_active dbc_poses dbc_reached dbc_swept_state dbc_probed dbc_probed_state dbc_focus dbc_zoom dbc_zoom_hook < "$out/stub.s")
# shellcheck disable=SC2086
timeout 20 "$out/harness" "$exe" "$out/stub.bin" 10000000 $labels

gcc -O1 -Wall -fPIE -pie -o "$out/veil" tests/veil_harness.c -lm
LUA_PATH="x64/scripts/?.lua" "${LUA:-lua}" -e 'io.write(require("dynamic_battle_camera.game.veil_port").stub)' > "$out/veil.s"
labels=$("$out/assemble" 10000000 "$out/veil.bin" dbc_veil_hook dbc_veiled < "$out/veil.s")
# shellcheck disable=SC2086
timeout 20 "$out/veil" "$exe" "$out/veil.bin" 10000000 $labels
