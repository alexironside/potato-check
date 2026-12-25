#!/usr/bin/env bash
# Joins src/ into the single file you put in Studio's Plugins folder.
set -euo pipefail
cd "$(dirname "$0")"
{
  echo "-- Potato Check v1.0.0. Built from src/ by build.sh, edit the files there instead."
  for m in Analyzer Collector Text; do
    echo "local $m = (function()"; cat "src/$m.luau"; echo "end)()"; echo
  done
  cat src/Main.luau
} > PotatoCheck.lua
echo "Built PotatoCheck.lua"
