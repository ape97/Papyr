#!/bin/zsh
# Regenerates all README media from the app itself (generated sample files, isolated home, no focus stealing):
#   docs/gifs/<scene>.gif, docs/screenshots/{light,dark}/<name>.png and docs/screenshots/hero-{light,dark}.png
# The app records its bare window, pointer and captions (Papyr/App/Demo.swift); scripts/compose.swift puts them on a
# fake macOS desktop (wallpaper in the icon's colours, menu bar, shadow, pointer, caption pill).
# Usage: scripts/media.sh [scene … | stills]   (needs a Release build in $PAPYR_BUILD_DIR, default build/dd.noindex, and Screen Recording for the terminal)
set -uo pipefail
cd "${0:A:h}/.."
trap '"$PWD"/scripts/unregister-build.sh' EXIT   # keep build copies out of Launchpad
export PAPYR_BUILD_DIR="${PAPYR_BUILD_DIR:-build/dd.noindex}"
app="$PAPYR_BUILD_DIR/Build/Products/Release/Papyr.app/Contents/MacOS/Papyr"
[[ -x $app ]] || { print "media: no build at $app (run PAPYR_BUILD_DIR=$PAPYR_BUILD_DIR scripts/check.sh)"; exit 1 }
raw=build/media/raw
icon=docs/images/icon.png
mkdir -p docs/gifs docs/screenshots/light docs/screenshots/dark build/media
xcrun swiftc -O -o build/media/compose scripts/compose.swift || { print "media: compose.swift failed to build"; exit 1 }
all=(open-scroll edit-text move-area auto-ocr pages sign redact-save library compose protect)
scenes=(${@:-$all})

# Composed frames -> GIF at 15 fps, at most 1200 px wide, one shared palette, only changed areas written per frame.
# Above 3 MB: fewer colours, then 12 fps.
gif() {
  local frames=build/media/frames-$1 out=docs/gifs/$1.gif colors fps
  rm -rf $frames; mkdir -p $frames
  build/media/compose --frames $raw/$1 $frames $icon >/dev/null || return 1
  for colors fps in 128 15 96 15 96 12; do
    ffmpeg -v error -y -f concat -i $frames/frames.txt \
      -vf "fps=${fps},scale='min(iw,1200)':-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=${colors}:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
      -loop 0 $out || return 1
    (( $(stat -f %z $out) <= 3 * 1024 * 1024 )) && break
  done
  print "media: $out $(( $(stat -f %z $out) / 1024 )) KB ($colors colours, $fps fps)"
}

# Still -> 256-colour PNG (error-diffusion dither; text and UI stay crisp), at most $3 px wide. Cuts ~1.6 MB to ~0.25-0.6 MB.
shrink() {
  ffmpeg -v error -y -i $1 -vf "scale='min(iw,$3)':-2:flags=lanczos,split[a][b];[a]palettegen=max_colors=256[p];[b][p]paletteuse=dither=sierra2_4a" $2
}

for s in $scenes; do
  [[ $s == stills ]] && continue
  rm -rf build/media/home
  rm -rf $raw/$s
  scripts/demo-run.sh $s $raw light >/dev/null || { print "media: scene $s failed (see $raw/run-$s.log)"; exit 1 }
  gif $s || { print "media: gif $s failed"; exit 1 }
done

if [[ $# -eq 0 || " $* " == *" stills "* ]]; then
  for look in light dark; do
    rm -rf build/media/home $raw/stills-$look build/media/stills-$look
    mkdir -p build/media/stills-$look
    scripts/demo-run.sh stills $raw/stills-$look $look >/dev/null || { print "media: stills ($look) failed"; exit 1 }
    build/media/compose --stills $raw/stills-$look build/media/stills-$look $icon $look >/dev/null || { print "media: compose stills ($look) failed"; exit 1 }
    # hero stays 2x (top of the README); gallery stills (shown 400 px wide, full size on click) at 1600 px
    shrink build/media/stills-$look/hero.png docs/screenshots/hero-$look.png 2560 || { print "media: shrink hero ($look) failed"; exit 1 }
    rm build/media/stills-$look/hero.png
    for f in build/media/stills-$look/*.png; do
      shrink $f docs/screenshots/$look/${f:t} 1600 || { print "media: shrink ${f:t} failed"; exit 1 }
    done
    print "media: docs/screenshots/$look ($(ls docs/screenshots/$look | wc -l | tr -d ' ') images) + hero-$look.png"
  done
fi
rm -rf build/media/home
