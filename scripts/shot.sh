#!/bin/zsh
# Window-only screenshot of the running app: scripts/shot.sh out.png
cd "${0:A:h}/.."
id=$(swift scripts/winshot.swift Papyr "${2:-}")
[[ -n "$id" ]] && screencapture -x -o -l "$id" "$1" || { print "no Papyr window"; exit 1 }
