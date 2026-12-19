#!/bin/zsh
# Build copies of Papyr.app must not show up in Launchpad / "Open With": drop the LaunchServices entries of every
# Papyr.app that lives inside THIS project's build/ folder. Positive list only: /Applications and anything else stay.
# Called at the end of check.sh and media.sh.
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
root="${0:A:h:h}/build/"
$LSR -dump 2>/dev/null | sed -n 's/^path: *\(.*\/Papyr\.app\)\( (0x[0-9a-f]*)\)\{0,1\}$/\1/p' | sort -u \
  | while IFS= read -r app; do
      case "$app" in "$root"*/Papyr.app) $LSR -u "$app" ;; esac
    done
exit 0
