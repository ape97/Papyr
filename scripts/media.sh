#!/bin/zsh
# Regenerates all README media from the app itself (generated sample files, isolated home, no focus stealing):
#   docs/gifs/<scene>.gif and docs/screenshots/{light,dark}/<name>.png
# Usage: scripts/media.sh [scene …]   (needs a Release build in $PAPYR_BUILD_DIR, default build/dd.noindex, and Screen Recording for the terminal)
set -uo pipefail
cd "${0:A:h}/.."
trap '"$PWD"/scripts/unregister-build.sh' EXIT   # keep build copies out of Launchpad
export PAPYR_BUILD_DIR="${PAPYR_BUILD_DIR:-build/dd.noindex}"
app="$PAPYR_BUILD_DIR/Build/Products/Release/Papyr.app/Contents/MacOS/Papyr"
[[ -x $app ]] || { print "media: no build at $app (run PAPYR_BUILD_DIR=$PAPYR_BUILD_DIR scripts/check.sh)"; exit 1 }
raw=build/media/raw
mkdir -p docs/gifs docs/screenshots/light docs/screenshots/dark
all=(open-scroll edit-text auto-ocr pages sign redact-save library compose protect)
scenes=(${@:-$all})

gif() {   # frames.json (per-frame durations) -> 15 fps GIF, at most 1100 px wide
  local dir=$raw/$1 out=docs/gifs/$1.gif
  python3 -c '
import json, sys
d = json.load(open(sys.argv[1] + "/frames.json"))
for f in d["frames"]: print("file %r\nduration %.4f" % (f["file"], f["duration"]))' $dir > $dir/list.txt
  ffmpeg -loglevel error -y -f concat -safe 0 -i $dir/list.txt \
    -vf "fps=15,scale='min(1100,iw)':-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=160:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
    -loop 0 $out || return 1
  print "media: $out $(( $(stat -f %z $out) / 1024 )) KB"
}

for s in $scenes; do
  [[ $s == stills ]] && continue
  rm -rf build/media/home
  scripts/demo-run.sh $s $raw light >/dev/null || { print "media: scene $s failed (see $raw/run-$s.log)"; exit 1 }
  gif $s || exit 1
done

if [[ $# -eq 0 || " $* " == *" stills "* ]]; then
  for look in light dark; do
    rm -rf build/media/home $raw/stills-$look
    scripts/demo-run.sh stills $raw/stills-$look $look >/dev/null || { print "media: stills ($look) failed"; exit 1 }
    for f in $raw/stills-$look/*.png; do sips -Z 1600 $f --out docs/screenshots/$look/${f:t} >/dev/null; done
    print "media: docs/screenshots/$look ($(ls docs/screenshots/$look | wc -l | tr -d ' ') images)"
  done
fi
rm -rf build/media/home
