#!/bin/zsh
# Build copies of Papyr.app must not show up in Launchpad / "Open With": drop every LaunchServices entry
# except /Applications/Papyr.app. Called at the end of check.sh and media.sh.
LSR=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
$LSR -dump 2>/dev/null | sed -n 's/^path: *\(.*Papyr[^ ]*\.app\).*/\1/p' | sed 's/ (0x[0-9a-f]*)//' | sort -u \
  | grep -v '^/Applications/Papyr.app$' | while read -r app; do $LSR -u "$app"; done
exit 0
