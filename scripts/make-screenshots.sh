#!/usr/bin/env bash
# Draws the pictures in docs/ again, from sample data. Nothing appears on screen.
#
#   ./scripts/make-screenshots.sh
set -euo pipefail
cd "$(dirname "$0")/.."

swift build
APP=.build/debug/WattDrop
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT

panel() {   # name, state, sections, open
  "$APP" --render "$OUT/$1.png" --width 340 --scale 2 --state "$2" --sections "$3" --open "$4" \
    --appearance "${5:-dark}" >/dev/null
}
panel panel-dark charging-phone none none
panel panel-light charging-phone none none light
panel charging charging none none
panel battery battery-two none none
panel assist assist-phone none none
panel full full none none
panel apps charging-phone apps apps
panel history charging-phone history history
panel hardware charging-phone hardware hardware
panel small charging-phone temperatures,fan,battery,awake temperatures,fan,battery,awake

"$APP" --render-window "$OUT" --height 620 >/dev/null
# Two pages that would leave the lower half empty.
mkdir "$OUT/short"
"$APP" --render-window "$OUT/short" --height 470 >/dev/null

compose() { swift scripts/compose.swift "$@"; }
for theme in dark light; do
  cp "$OUT/panel-$theme.png" "docs/panel-$theme.png"
  compose "docs/window-$theme.png" "$OUT/short/overview-$theme.png"
done
compose docs/states.png "$OUT"/{charging,battery,assist,full}.png
compose docs/sections.png "$OUT"/{apps,history,hardware,small}.png
compose docs/window-fan.png "$OUT/fan-dark.png"
compose docs/window-battery.png "$OUT/battery-dark.png"
compose docs/window-temperatures.png "$OUT/temperatures-dark.png"
compose docs/window-menubar.png "$OUT/menuBar-window-dark.png"
compose docs/install-helper.png "$OUT/short/general-install-dark.png"
ls -l docs/*.png
