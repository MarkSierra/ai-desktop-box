#!/bin/sh
# Installs the latest release of ai-desktop-box:
#   curl -fsSL https://marksierra.github.io/ai-desktop-box/install.sh | bash
#
# It downloads ai-desktop-box.sh to a temporary folder, runs "install" and removes
# the download again. The script copies itself to ~/.local/bin/ai-desktop-box.
# UNOFFICIAL. Not affiliated with or endorsed by Anthropic.

set -eu

URL="${AI_DESKTOP_BOX_URL:-https://github.com/MarkSierra/ai-desktop-box/releases/latest/download/ai-desktop-box.sh}"

# Everything is in a function, so that a download that breaks off runs nothing
main() {
  tmp=$(mktemp -d)
  trap 'rm -rf "$tmp"' EXIT
  echo "Downloading ai-desktop-box..."
  curl -fsSL "$URL" -o "$tmp/ai-desktop-box.sh"
  # Standard input is this script when piped, so read answers from the terminal
  if [ ! -t 0 ] && (: < /dev/tty) 2>/dev/null; then
    bash "$tmp/ai-desktop-box.sh" install "$@" < /dev/tty
  else
    bash "$tmp/ai-desktop-box.sh" install "$@" < /dev/null
  fi
}

main "$@"
