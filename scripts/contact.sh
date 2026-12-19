#!/bin/zsh
# Contact sheet of a frame folder or GIF: scripts/contact.sh <dir|gif> <out.png> [every-nth]
src=$1; out=$2; n=${3:-6}
if [[ -d $src ]]; then ffmpeg -loglevel error -y -pattern_type glob -i "$src/*.png" -vf "select='not(mod(n\,$n))',scale=440:-1,tile=3x5" -frames:v 1 "$out"
else ffmpeg -loglevel error -y -i "$src" -vf "select='not(mod(n\,$n))',scale=440:-1,tile=3x5" -frames:v 1 "$out"; fi
