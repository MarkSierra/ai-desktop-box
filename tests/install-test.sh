#!/bin/bash
# Installs Claude Desktop from Anthropic's real repository into a real Ubuntu
# container and checks the result. Made for GitHub's runners (needs Docker). It
# doesn't show the app: nobody checks here how it looks or whether sign-in works.
# Single-quoted commands run inside the container
# shellcheck disable=SC2016

set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/tests/bin:$PATH" XDG_CURRENT_DESKTOP="${XDG_CURRENT_DESKTOP:-COSMIC}"
box=ai-desktop-box
cli="$HOME/.local/bin/ai-desktop-box"

ok()   { echo "ok: $1"; }
fail() { echo "::error::$1"; exit 1; }
check() { local what="$1"; shift; if "$@"; then ok "$what"; else fail "$what"; fi; }
inside() { toolbox run -c "$box" bash -c "$1"; }
entry_ok() { grep -q "^Exec=toolbox run -c $box claude-desktop" "$HOME"/.local/share/applications/*Claude*.desktop; }
icons_ok() { [[ -n $(find "$HOME/.local/share/icons" -type f) ]]; }
links_ok() { [[ $(inside 'readlink -f "$(command -v xdg-open)"') == *flatpak* ]]; }
libs_ok() {
  local missing
  missing=$(inside 'd=$(dirname "$(readlink -f /usr/bin/claude-desktop)")
    find "$d" -maxdepth 1 -type f -perm -u+x -exec ldd {} + 2>/dev/null | grep "not found" | sort -u || true')
  [[ -z $missing ]] || { echo "$missing"; return 1; }
}
gone() { ! podman container exists "$box" && [[ ! -e $cli ]] && ! compgen -G "$HOME/.local/share/applications/*Claude*.desktop" >/dev/null; }

echo "== install"
bash ai-desktop-box.sh install
"$cli" status
check "app is installed" inside 'dpkg-query -W claude-desktop'
check "wrapper is used" inside '[ "$(command -v claude-desktop)" = /usr/local/bin/claude-desktop ]'
check "own font configuration" inside 'FONTCONFIG_FILE=/usr/local/etc/ai-desktop-box/fonts.conf fc-match sans-serif'
check "menu entry" entry_ok
check "icons" icons_ok
check "links go to the host" links_ok
check "no missing libraries" libs_ok

echo "== update, rollback list, report"
"$cli" update -y
"$cli" rollback --list
"$cli" report > /tmp/report.txt
check "report has no user name" bash -c '! grep -qw "$USER" <(sed "/^==>/d" /tmp/report.txt)'

if [[ ${1:-} != --short ]]; then
  echo "== reinstall"
  "$cli" reinstall -y
  check "app is installed again" inside 'dpkg-query -W claude-desktop'
fi

echo "== uninstall"
"$cli" uninstall -y
check "everything is removed" gone
echo "All checks passed."
