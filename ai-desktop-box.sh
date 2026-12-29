#!/usr/bin/env bash
#
# ai-desktop-box - Run Claude Desktop for Linux (beta) on immutable and other Linux
# systems with Toolbx (Fedora Kinoite, KDE Linux, ...) inside an Ubuntu container.
#
# UNOFFICIAL. Not affiliated with or endorsed by Anthropic.
# The app itself is installed from Anthropic's official APT repository and is
# never modified or redistributed by this script.
#
# Usage: ai-desktop-box.sh <command> [options]
#        ai-desktop-box.sh help
#
# License: MIT

# Single-quoted command strings below are expanded inside the container, not here.
# shellcheck disable=SC2016

set -euo pipefail

VERSION="1.2.0"

# --------------------------------------------------------------------------
# Settings (override with environment variables or ~/.config/ai-desktop-box.conf)
# --------------------------------------------------------------------------
CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/ai-desktop-box.conf"
_env_container="${AI_DESKTOP_BOX_CONTAINER-}"
_env_release="${AI_DESKTOP_BOX_RELEASE-}"
if [[ -f "$CONFIG_FILE" ]]; then
  # shellcheck source=/dev/null
  . "$CONFIG_FILE"
fi
# Precedence: environment > config file > default
CONTAINER="${_env_container:-${AI_DESKTOP_BOX_CONTAINER:-ai-desktop-box}}"
UBUNTU_RELEASE="${_env_release:-${AI_DESKTOP_BOX_RELEASE:-26.04}}"
# State kept in the config file: the script version last applied to the container,
# and which host changes "cowork" made (so that uninstall undoes only those)
APPLIED_VERSION="${AI_DESKTOP_BOX_APPLIED_VERSION:-}"
COWORK_KVM_GROUP="${AI_DESKTOP_BOX_COWORK_KVM_GROUP:-0}"
COWORK_VSOCK="${AI_DESKTOP_BOX_COWORK_VSOCK:-0}"
VSOCK_FILE="/etc/modules-load.d/vhost_vsock.conf"

# Where this script is published (used by self-update and the update check)
GITHUB_REPO="MarkSierra/ai-desktop-box"
# Only published releases are offered, never the development state on main
SCRIPT_URL="https://github.com/$GITHUB_REPO/releases/latest/download/ai-desktop-box.sh"

# Anthropic's APT repository and signing key (see Anthropic's Linux docs)
KEY_URL="https://downloads.claude.ai/claude-desktop/key.asc"
REPO_URL="https://downloads.claude.ai/claude-desktop/apt/stable"
KEY_FINGERPRINT="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"

# Installed next to claude-desktop: keyring client library, sound, tray icon, sandbox and SSH for Claude
# Code, emoji font, and the portal-based xdg-open. "update" adds missing ones.
EXTRA_PACKAGES="libsecret-1-0 libasound2t64 libayatana-appindicator3-1 bubblewrap socat openssh-client fonts-noto-color-emoji flatpak-xdg-utils"

# Only needed for Cowork tasks that run on this computer (Team and Enterprise plans)
COWORK_PACKAGES="qemu-system-x86 ovmf virtiofsd"

# Files created on the host
APPS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
ICONS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/icons"
# Named like the file in Anthropic's package once installed (1.1.0 and older used
# the container name)
DESKTOP_FILE="${AI_DESKTOP_BOX_DESKTOP_FILE:-$APPS_DIR/$CONTAINER.desktop}"
BIN_FILE="$HOME/.local/bin/ai-desktop-box"

# Full output of the last install, update, rollback or cowork
LOG_FILE="${XDG_STATE_HOME:-$HOME/.local/state}/ai-desktop-box/last.log"
REPORT_FILE="$(dirname "$LOG_FILE")/report.txt"

ASSUME_YES=0
# Exported, so that it survives the restart after a script update
export AI_DESKTOP_BOX_VERBOSE="${AI_DESKTOP_BOX_VERBOSE:-0}"

# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------
if [[ -t 1 ]]; then
  C_BOLD=$'\e[1m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_RED=$'\e[31m'; C_OFF=$'\e[0m'
else
  C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_OFF=""
fi

step() { printf '%s==>%s %s\n' "$C_BOLD$C_GREEN" "$C_OFF$C_BOLD" "$*$C_OFF"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '%sWarning:%s %s\n' "$C_YELLOW" "$C_OFF" "$*" >&2; }
die()  { printf '%sError:%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

confirm() {
  [[ $ASSUME_YES -eq 1 ]] && return 0
  local reply
  read -r -p "$1 [y/N] " reply
  [[ $reply =~ ^[Yy]$ ]]
}

save_config() {
  mkdir -p "$(dirname "$CONFIG_FILE")"
  {
    printf 'AI_DESKTOP_BOX_CONTAINER=%q\n' "$CONTAINER"
    printf 'AI_DESKTOP_BOX_RELEASE=%q\n' "$UBUNTU_RELEASE"
    printf 'AI_DESKTOP_BOX_APPLIED_VERSION=%q\n' "$APPLIED_VERSION"
    printf 'AI_DESKTOP_BOX_DESKTOP_FILE=%q\n' "$DESKTOP_FILE"
    printf 'AI_DESKTOP_BOX_COWORK_KVM_GROUP=%q\n' "$COWORK_KVM_GROUP"
    printf 'AI_DESKTOP_BOX_COWORK_VSOCK=%q\n' "$COWORK_VSOCK"
  } > "$CONFIG_FILE"
}

container_exists() {
  podman container exists "$CONTAINER" 2>/dev/null
}

# Run a command string inside the container. Extra arguments become $1, $2, ...
in_box() {
  local script="$1"; shift
  toolbox run -c "$CONTAINER" bash -c "set -euo pipefail; $script" ai-desktop-box "$@"
}

start_log() {
  mkdir -p "$(dirname "$LOG_FILE")"
  printf 'ai-desktop-box %s: %s, %s\n' "$VERSION" "$1" "$(date)" > "$LOG_FILE"
}

# Like in_box, but writes the output to the log and only shows lines marked with
# "@@ ". With --verbose everything is shown. Stops the script on failure.
in_box_logged() {
  local line
  if ! in_box "$@" 2>&1 | while IFS= read -r line; do
      printf '%s\n' "$line" >> "$LOG_FILE"
      if [[ $line == "@@ "* ]]; then
        info "${line#@@ }"
      elif [[ $AI_DESKTOP_BOX_VERBOSE -eq 1 ]]; then
        printf '%s\n' "$line"
      fi
    done
  then
    if [[ $AI_DESKTOP_BOX_VERBOSE -ne 1 ]]; then
      echo "Last lines of the output:" >&2
      tail -n 15 "$LOG_FILE" | sed 's/^@@ //; s/^/  | /' >&2
    fi
    die "Something went wrong in the container. Full log: $LOG_FILE"
  fi
}

preflight() {
  [[ $EUID -ne 0 ]] || die "Do not run this script as root or with sudo."
  if [[ -e /run/.containerenv || -e /run/.toolboxenv ]]; then
    die "Run this script on the host, not inside a container."
  fi
  command -v toolbox >/dev/null || die "toolbox is not installed. See https://containertoolbx.org/"
  command -v podman  >/dev/null || die "podman is not installed."
  [[ $CONTAINER =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || die "Invalid container name: $CONTAINER"
  case "$(uname -m)" in
    x86_64|aarch64) ;;
    *) die "Unsupported architecture: $(uname -m). Claude Desktop supports x86_64 and arm64." ;;
  esac
}

require_container() {
  container_exists || die "Container '$CONTAINER' does not exist. Run: $0 install"
}

# --------------------------------------------------------------------------
# Container side: install / update the app
# --------------------------------------------------------------------------
# Brings the container to the state this script version expects. Safe to run
# repeatedly: install and update both use it, so packages added in a newer
# script version are installed by the next update.
# Runs inside the container. Arguments: $1 key URL, $2 repo URL, $3 fingerprint,
# $4 extra packages (separated by spaces)
read -r -d '' BOX_PROVISION <<'EOS' || true
APT="sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -q"

echo "@@ Updating container packages..."
$APT update
$APT upgrade
$APT install curl gnupg ca-certificates

echo "@@ Downloading and verifying Anthropic's signing key..."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "$1" -o "$tmp/key.asc"
fpr=$(GNUPGHOME="$tmp" gpg --batch --quiet --show-keys --with-colons "$tmp/key.asc" \
      | awk -F: '$1=="fpr" {print $10; exit}')
if [ "$fpr" != "$3" ]; then
  echo "@@ Key fingerprint mismatch!"
  echo "@@ expected: $3"
  echo "@@ got:      ${fpr:-<none>}"
  exit 1
fi
echo "@@ Fingerprint OK: $fpr"
sudo install -m 0644 "$tmp/key.asc" /usr/share/keyrings/claude-desktop-archive-keyring.asc

echo "@@ Adding Anthropic's APT repository..."
echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] $2 stable main" \
  | sudo tee /etc/apt/sources.list.d/claude-desktop.list >/dev/null

echo "@@ Installing Claude Desktop (this can take a few minutes)..."
$APT update
# Skip recommends: QEMU (Cowork only) and gnome-keyring (conflicts with KWallet)
# After a rollback the app is held at the chosen version, so leave it alone
if apt-mark showhold | grep -qx claude-desktop; then
  echo "@@ claude-desktop is held at its current version (see: rollback --undo)"
else
  $APT install --no-install-recommends claude-desktop
fi
$APT install $4

echo "@@ Routing links to the host's default browser..."
for f in xdg-open xdg-email; do
  p=$(dpkg -L flatpak-xdg-utils | grep "/$f\$" | head -n1 || true)
  if [ -n "$p" ]; then
    sudo ln -sf "$p" "/usr/local/bin/$f"
  else
    echo "@@ Could not find $f in flatpak-xdg-utils; links may not open."
  fi
done
# All containers share ~/.cache/fontconfig, and font directories have the same
# paths in each of them. A cache written by another container can make text
# invisible, so the app gets a copy of the font configuration with its own cache.
echo "@@ Setting up the fonts..."
sudo mkdir -p /usr/local/etc/ai-desktop-box
sed -e 's|<cachedir prefix="xdg">fontconfig</cachedir>|<cachedir prefix="xdg">ai-desktop-box/fontconfig</cachedir>|' \
    -e '/<cachedir>~\/.fontconfig<\/cachedir>/d' \
    -e 's|\(<include ignore_missing="yes">\)conf.d</include>|\1/etc/fonts/conf.d</include>|' \
    /etc/fonts/fonts.conf > "$tmp/fonts.conf"
if grep 'ai-desktop-box/fontconfig' "$tmp/fonts.conf" >/dev/null; then
  sudo install -m 0644 "$tmp/fonts.conf" /usr/local/etc/ai-desktop-box/fonts.conf
else
  sudo rm -f /usr/local/etc/ai-desktop-box/fonts.conf
  echo "@@ Unknown font configuration, using the shared font cache."
fi

# Electron picks the keyring by desktop name and falls back to a hard-coded
# password on desktops it doesn't know (COSMIC, Sway, ...). This wrapper comes
# first in PATH and points it to the host's keyring there. It checks at every
# start, because the same home folder can be used with different desktops.
echo "@@ Setting up the keyring for all desktops..."
sudo tee /usr/local/bin/claude-desktop >/dev/null <<'WRAPPER'
#!/bin/sh
# Added by ai-desktop-box
if [ -r /usr/local/etc/ai-desktop-box/fonts.conf ]; then
  export FONTCONFIG_FILE=/usr/local/etc/ai-desktop-box/fonts.conf
fi
case ":${XDG_CURRENT_DESKTOP:-}:" in
  ::) ;;
  *:KDE:*|*:GNOME:*|*:XFCE:*|*:X-Cinnamon:*|*:Pantheon:*|*:Deepin:*|*:UKUI:*|*:Unity:*) ;;
  *)
    case " $* " in
      *" --password-store="*) ;;
      *) set -- --password-store=gnome-libsecret "$@" ;;
    esac ;;
esac
exec /usr/bin/claude-desktop "$@"
WRAPPER
sudo chmod 0755 /usr/local/bin/claude-desktop

echo "@@ Claude Desktop $(dpkg-query -W -f='${Version}' claude-desktop) is installed"
EOS

# Prepended to the previews below: turns the output of "apt-get -s" into one line
# per package (+ new, ~ changed, - removed)
read -r -d '' BOX_FORMAT <<'EOS' || true
export LC_ALL=C
format_changes() {
  awk '
  ($1 != "Inst" && $1 != "Remv") || seen[$1 $2]++ { next }
  $1 == "Remv" { printf "  - %s %s (removed)\n", $2, substr($3, 2, length($3) - 2); next }
  $3 ~ /^\[/   { printf "  ~ %s %s -> %s\n", $2, substr($3, 2, length($3) - 2), substr($4, 2); next }
               { printf "  + %s %s (new)\n", $2, substr($3, 2) }'
}
EOS

# Simulates what BOX_PROVISION and BOX_CLEANUP would do and prints one line per
# package. Only refreshes the package lists. Argument: $1 extra packages
read -r -d '' BOX_PREVIEW <<'EOS' || true
sudo apt-get -q update >/dev/null
app_sim=(apt-get -s --no-install-recommends install claude-desktop)
if apt-mark showhold | grep -qx claude-desktop; then app_sim=(true); fi
sim=$(apt-get -s upgrade &&
      "${app_sim[@]}" &&
      apt-get -s install curl gnupg ca-certificates $1 &&
      apt-get -s autoremove)
printf '%s\n' "$sim" | format_changes
EOS

# Prints "installed<TAB>target" for a rollback. The target is $1 if given, else the
# version used before the last update, else the next older one in the repository.
read -r -d '' BOX_ROLLBACK_TARGET <<'EOS' || true
want="${1:-}"
sudo apt-get -q update >/dev/null
cur=$(dpkg-query -W -f='${Version}' claude-desktop)
versions=$(apt-cache madison claude-desktop | awk '{print $3}' | uniq)
available() { printf '%s\n' "$versions" | grep -Fx -- "$1" >/dev/null; }
older() { dpkg --compare-versions "$1" lt "$cur"; }
target=""
if [ -n "$want" ]; then
  if available "$want"; then target="$want"; fi
else
  prev=$(sudo sh -c 'cat /var/log/dpkg.log.1 /var/log/dpkg.log 2>/dev/null || true' \
         | awk '$3 == "upgrade" && $4 ~ /^claude-desktop(:|$)/ {v=$5} END {print v}')
  if [ -n "$prev" ] && older "$prev" && available "$prev"; then
    target="$prev"
  else
    for v in $versions; do
      if older "$v"; then target="$v"; break; fi
    done
  fi
fi
printf '%s\t%s\n' "$cur" "$target"
EOS

# Installs claude-desktop version $1 and holds it there
read -r -d '' BOX_ROLLBACK <<'EOS' || true
sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -q --no-install-recommends \
  --allow-downgrades --allow-change-held-packages install "claude-desktop=$1"
sudo apt-mark hold claude-desktop >/dev/null
EOS

read -r -d '' BOX_CLEANUP <<'EOS' || true
sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -q autoremove
sudo apt-get clean
EOS

# --------------------------------------------------------------------------
# Host side: menu entry and icons
# --------------------------------------------------------------------------
# True if menu entry $1 starts the app in this container
is_our_entry() {
  grep -F "Exec=toolbox run -c $CONTAINER " "$1" >/dev/null
}

install_desktop_entry() {
  step "Refreshing the application menu entry"
  mkdir -p "$APPS_DIR" "$ICONS_DIR"

  local src
  src=$(in_box 'dpkg -L claude-desktop | grep -E "^/usr/share/applications/.*\.desktop$" | head -n1' | tr -d '\r')
  [[ -n $src ]] || die "Could not find the app's .desktop file inside the container."

  local tmp
  tmp=$(mktemp)
  in_box 'cat "$1"' "$src" \
    | sed -e "s|^Exec=|Exec=toolbox run -c $CONTAINER |" \
          -e '/^TryExec=/d' -e '/^DBusActivatable=/d' > "$tmp"
  grep -q '^\[Desktop Entry\]' "$tmp" || { rm -f "$tmp"; die "The generated menu entry is invalid."; }

  # Icons: copy the themed icon named in the .desktop file to the host
  local icon
  icon=$(sed -n 's/^Icon=//p' "$tmp" | head -n1)
  if [[ $icon == /* ]]; then
    # Absolute path inside the container: copy it and point the entry to the copy
    local ext="${icon##*.}" dest="$ICONS_DIR/$CONTAINER.${icon##*.}"
    [[ $ext == "$icon" ]] && dest="$ICONS_DIR/$CONTAINER.png"
    in_box 'cat "$1"' "$icon" > "$dest"
    sed -i "s|^Icon=.*|Icon=$dest|" "$tmp"
  elif [[ -n $icon ]]; then
    in_box 'cd /usr/share/icons && find hicolor -name "$1.*" -exec cp --parents {} "$2/" \;
            for f in /usr/share/pixmaps/"$1".*; do [ -e "$f" ] && cp "$f" "$2/"; done; true' \
      "$icon" "$ICONS_DIR"
  fi

  # Use the package's own file name, so that desktops can match windows to the
  # entry. Keep the container name if another installation already uses that file.
  local old="$DESKTOP_FILE" new
  new="$APPS_DIR/$(basename "$src")"
  if [[ -e $new ]] && ! is_our_entry "$new"; then
    warn "$new belongs to another installation, using a different name."
    new="$APPS_DIR/$CONTAINER.desktop"
  fi
  install -m 0644 "$tmp" "$new"
  if [[ $old != "$new" && -f $old ]] && is_our_entry "$old"; then
    rm -f "$old"
  fi
  DESKTOP_FILE="$new"
  save_config
  rm -f "$tmp"
  command -v update-desktop-database >/dev/null && update-desktop-database "$APPS_DIR" 2>/dev/null || true
  info "Menu entry: $DESKTOP_FILE"
}

remove_desktop_entry() {
  if [[ -f $DESKTOP_FILE ]] && is_our_entry "$DESKTOP_FILE"; then
    local icon
    icon=$(sed -n 's/^Icon=//p' "$DESKTOP_FILE" | head -n1)
    if [[ $icon == /* ]]; then
      [[ $icon == "$ICONS_DIR"/* ]] && rm -f "$icon"
    elif [[ -n $icon && -d $ICONS_DIR ]]; then
      find "$ICONS_DIR" -name "$icon.*" -delete 2>/dev/null || true
    fi
    rm -f "$DESKTOP_FILE"
    command -v update-desktop-database >/dev/null && update-desktop-database "$APPS_DIR" 2>/dev/null || true
    info "Removed menu entry and icons"
  fi
}

install_helpers() {
  step "Installing the ai-desktop-box command"
  mkdir -p "$(dirname "$BIN_FILE")"
  local self
  self=$(readlink -f "${BASH_SOURCE[0]}")
  if [[ ! -f $self ]]; then
    warn "Not running from a file, so the ai-desktop-box command was not installed."
  elif [[ $self != "$(readlink -f "$BIN_FILE" 2>/dev/null || true)" ]]; then
    install -m 0755 "$self" "$BIN_FILE"
  fi
  APPLIED_VERSION="$VERSION"
  save_config
  info "Command:  $BIN_FILE   (run 'ai-desktop-box help')"
}

# --------------------------------------------------------------------------
# Commands
# --------------------------------------------------------------------------
cmd_install() {
  preflight
  step "Installing Claude Desktop in Toolbox container '$CONTAINER' (Ubuntu $UBUNTU_RELEASE)"

  if container_exists; then
    info "Container already exists, reusing it"
  else
    step "Creating the container"
    toolbox -y create --distro ubuntu --release "$UBUNTU_RELEASE" "$CONTAINER" \
      || die "Could not create the container. Try another release: AI_DESKTOP_BOX_RELEASE=24.04 $0 install"
  fi

  step "Installing the app inside the container"
  start_log install
  in_box_logged "$BOX_PROVISION" "$KEY_URL" "$REPO_URL" "$KEY_FINGERPRINT" "$EXTRA_PACKAGES"

  install_desktop_entry
  install_helpers

  step "Done"
  info "Start Claude from your application menu (log out and back in if it doesn't show up yet)."
  info "Update later with: ai-desktop-box update"
  if [[ ${XDG_CURRENT_DESKTOP:-} == *GNOME* ]]; then
    echo
    info "GNOME hides tray icons by default. To see Claude's icon (and quit the app from it),"
    info "install the 'AppIndicator Support' extension:"
    info "https://extensions.gnome.org/extension/615/appindicator-support/"
  fi
}

cmd_update() {
  preflight
  require_container
  offer_script_update
  if [[ $ASSUME_YES -eq 0 && -t 0 ]]; then
    check_container_changes
    # A new script version can change settings even when no package changes
    if [[ $CHANGES_KNOWN -eq 1 && -z $CHANGES && $APPLIED_VERSION == "$VERSION" ]]; then
      info "Everything is up to date."
      return 0
    fi
    if ! confirm_container_update; then
      info "The app and container were not changed."
      return 0
    fi
  fi
  step "Updating '$CONTAINER'"
  start_log update
  in_box_logged "$BOX_PROVISION" "$KEY_URL" "$REPO_URL" "$KEY_FINGERPRINT" "$EXTRA_PACKAGES"
  in_box_logged "$BOX_CLEANUP"
  install_desktop_entry
  APPLIED_VERSION="$VERSION"
  save_config
  step "Done. Restart Claude (Quit from the tray icon) to use the new version."
}

# Prints the version in a downloaded script file
script_version_of() {
  sed -n 's/^VERSION="\([^"]*\)"$/\1/p' "$1" | head -n1
}

# True if version $1 is newer than $2
version_newer() {
  [[ $1 != "$2" && $(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n1) == "$1" ]]
}

repo_configured() {
  [[ $GITHUB_REPO != *"<"* ]]
}

# Downloads the published script to file $1 and checks that it looks valid
download_script() {
  curl -fsSL --max-time "$2" "$SCRIPT_URL" -o "$1" 2>/dev/null || return 1
  [[ -n $(script_version_of "$1") && $(head -n1 "$1") == '#!'*bash* ]] || return 1
  bash -n "$1" 2>/dev/null
}

# Shows what would change between the running script and file $1
show_script_changes() {
  local self pager=(cat) color=never
  self=$(readlink -f "${BASH_SOURCE[0]}")
  if [[ -t 1 ]] && command -v less >/dev/null; then
    pager=(less -R)
    color=always
  fi
  # diff exits with 1 when the files differ, which is expected here
  { diff -u --color="$color" --label "installed ($VERSION)" --label "new ($(script_version_of "$1"))" \
      "$self" "$1" || true; } | "${pager[@]}" || true
}

# Asks whether to replace the script with file $1. Default is no.
confirm_script_update() {
  [[ $ASSUME_YES -eq 1 ]] && return 0
  local reply
  while true; do
    read -r -p "Update the ai-desktop-box script? [y]es / [d]iff (show changes) / [N]o: " reply || return 1
    case "$reply" in
      [Yy]) return 0 ;;
      [Dd]) show_script_changes "$1" ;;
      *) return 1 ;;
    esac
  done
}

# Installs exactly the file that was shown to the user. Doesn't touch the container.
replace_script() {
  local latest
  latest=$(script_version_of "$1")
  mkdir -p "$(dirname "$BIN_FILE")"
  install -m 0755 "$1" "$BIN_FILE"
  rm -f "$1"
  step "ai-desktop-box script updated to $latest"
}

# Finds out what an update would change in the container, without changing it.
# Sets CHANGES (one line per package) and CHANGES_KNOWN.
CHANGES=""
CHANGES_KNOWN=0
check_container_changes() {
  info "Checking for changes in '$CONTAINER'..."
  if CHANGES=$(in_box "$BOX_FORMAT"$'\n'"$BOX_PREVIEW" "$EXTRA_PACKAGES"); then
    CHANGES_KNOWN=1
  else
    warn "Could not check for package changes."
    return 0
  fi
  if app_is_held; then
    info "Claude Desktop is held at its current version. Undo with: ai-desktop-box rollback --undo"
  fi
  if [[ -n $CHANGES ]]; then
    info "$(grep -c . <<< "$CHANGES") package(s) would change."
  elif [[ $APPLIED_VERSION != "$VERSION" ]]; then
    info "No package changes, but ai-desktop-box $VERSION has not been applied to this container yet."
  fi
}

show_container_changes() {
  if [[ $CHANGES_KNOWN -eq 0 ]]; then
    warn "The list of changes is not available."
  elif [[ -z $CHANGES ]]; then
    info "No package changes. The update refreshes the setup and the menu entry."
  elif [[ -t 1 ]] && command -v less >/dev/null; then
    # Long lists open in a pager, short ones are printed directly
    less -FX <<< "$CHANGES" || true
  else
    printf '%s\n' "$CHANGES"
  fi
}

app_is_held() {
  in_box 'apt-mark showhold | grep -x claude-desktop >/dev/null'
}

# Asked before the container is updated. Default is no.
confirm_container_update() {
  local reply
  while true; do
    read -r -p "Update the app and container? [y]es / [d]iff (show changes) / [N]o: " reply || return 1
    case "$reply" in
      [Yy]) return 0 ;;
      [Dd]) show_container_changes ;;
      *) return 1 ;;
    esac
  done
}

# Called by update. Never replaces the script without an interactive yes, and
# never fails the update when the check itself doesn't work.
offer_script_update() {
  repo_configured || return 0
  local tmp latest
  tmp=$(mktemp)
  if download_script "$tmp" 10; then
    latest=$(script_version_of "$tmp")
    if version_newer "$latest" "$VERSION"; then
      warn "ai-desktop-box $latest is available (you have $VERSION)."
      if [[ $ASSUME_YES -eq 1 || ! -t 0 ]]; then
        info "Get it with: ai-desktop-box self-update"
      elif confirm_script_update "$tmp"; then
        replace_script "$tmp"
        exec "$BIN_FILE" update
      else
        info "Keeping ai-desktop-box $VERSION. Get the new version later with: ai-desktop-box self-update"
      fi
    fi
  fi
  rm -f "$tmp"
}

cmd_self_update() {
  preflight
  repo_configured || die "No GitHub repository configured in this script (GITHUB_REPO)."
  step "Checking for a new ai-desktop-box version"
  local tmp latest
  tmp=$(mktemp)
  if ! download_script "$tmp" 30; then
    rm -f "$tmp"
    die "Could not download a valid ai-desktop-box script from $SCRIPT_URL"
  fi
  latest=$(script_version_of "$tmp")

  info "Installed: $VERSION"
  info "Latest:    $latest"
  if ! version_newer "$latest" "$VERSION"; then
    info "You already have the latest version."
    rm -f "$tmp"
    return 0
  fi
  info "Changelog: https://github.com/$GITHUB_REPO/releases/latest"
  if ! confirm_script_update "$tmp"; then
    rm -f "$tmp"
    echo "Aborted."
    return 0
  fi
  replace_script "$tmp"

  # The container is a separate decision: update asks before changing it, and the
  # new version knows which packages it needs. -y only covers the script.
  if [[ $ASSUME_YES -eq 0 && -t 0 ]] && container_exists; then
    exec "$BIN_FILE" update
  fi
  info "The app and container were not changed. Update them with: ai-desktop-box update"
}

cmd_rollback() {
  preflight
  require_container
  local want="" undo=0 list=0 a
  for a in "$@"; do
    case "$a" in
      --undo) undo=1 ;;
      --list) list=1 ;;
      -*) die "Unknown option for rollback: $a" ;;
      *) want="$a" ;;
    esac
  done
  [[ -z $want || $want =~ ^[0-9][0-9A-Za-z.+~:-]*$ ]] || die "Invalid version: $want"

  if [[ $list -eq 1 ]]; then
    info "Newest versions in Anthropic's repository:"
    in_box 'sudo apt-get -q update >/dev/null
            apt-cache madison claude-desktop | awk "{print \$3}" | uniq | sed -n "1,15s/^/      /p"'
    return 0
  fi

  if [[ $undo -eq 1 ]]; then
    if ! app_is_held; then
      info "Claude Desktop is not held at a version. Nothing to undo."
      return 0
    fi
    in_box 'sudo apt-mark unhold claude-desktop >/dev/null'
    step "Claude Desktop gets updates again"
    info "Install the newest version with: ai-desktop-box update"
    return 0
  fi

  local result current target
  info "Looking for the version to go back to..."
  result=$(in_box "$BOX_ROLLBACK_TARGET" "$want") || die "Could not read the available versions."
  current="${result%%$'\t'*}"
  target="${result##*$'\t'}"
  if [[ -z $target ]]; then
    [[ -n $want ]] && die "Version $want is not in the repository. See: ai-desktop-box rollback --list"
    die "There is no version older than $current in the repository."
  fi

  if [[ $target == "$current" ]]; then
    info "Claude Desktop $current is already installed. This only holds it at that version."
  else
    info "Installed: $current"
    info "Target:    $target"
  fi
  info "Updates of Claude Desktop stay off until you run: ai-desktop-box rollback --undo"
  confirm "Continue?" || { echo "Aborted."; return 0; }

  step "Installing Claude Desktop $target"
  start_log rollback
  in_box_logged "$BOX_ROLLBACK" "$target"
  install_desktop_entry
  step "Done. Restart Claude (Quit from the tray icon) to use version $target."
}

# Undoes the host changes recorded by "cowork". Failing here doesn't stop uninstall.
undo_cowork() {
  step "Undoing the Cowork changes on the host (needs sudo)"
  if [[ $COWORK_VSOCK -eq 1 ]]; then
    if sudo rm -f "$VSOCK_FILE"; then
      info "Removed $VSOCK_FILE"
      COWORK_VSOCK=0
    else
      warn "Could not remove $VSOCK_FILE. Remove it with: sudo rm $VSOCK_FILE"
    fi
  fi
  if [[ $COWORK_KVM_GROUP -eq 1 ]]; then
    if sudo gpasswd -d "$USER" kvm >/dev/null; then
      info "Removed $USER from the kvm group (takes effect after the next login)"
      COWORK_KVM_GROUP=0
    else
      warn "Could not leave the kvm group. Try: sudo gpasswd -d $USER kvm"
    fi
  fi
}

# Prints the apt install commands that somebody ran by hand in the container
read -r -d '' BOX_OWN_INSTALLS <<'EOS' || true
zcat -f /var/log/apt/history.log* 2>/dev/null | sed -n 's/^Commandline: //p' \
  | grep -E '(^| )install( |$)' | grep -v '^apt-get -y -q ' | sort -u || true
EOS

# Asked before the container is replaced. $1: own apt commands. Default is no.
confirm_reinstall() {
  [[ $ASSUME_YES -eq 1 ]] && return 0
  local reply
  while true; do
    read -r -p "Rebuild the container? [y]es / [d]etails (what you installed) / [N]o: " reply || return 1
    case "$reply" in
      [Yy]) return 0 ;;
      [Dd])
        if [[ -n $1 ]]; then
          info "apt install commands found in the old container:"
          printf '%s\n' "$1" | sed 's/^/      /'
        else
          info "No packages of your own found in the old container."
        fi
        ;;
      *) return 1 ;;
    esac
  done
}

cmd_reinstall() {
  preflight
  local release="" a
  for a in "$@"; do
    case "$a" in
      -*) die "Unknown option for reinstall: $a" ;;
      *) release="$a" ;;
    esac
  done
  [[ -z $release || $release =~ ^[0-9]{2}\.[0-9]{2}$ ]] || die "Invalid Ubuntu release: $release (example: 26.04)"
  require_container
  if [[ -n $release ]]; then UBUNTU_RELEASE="$release"; fi

  # The old container may be broken, so none of these checks may stop the script
  local current own had_qemu=0
  current=$(in_box '. /etc/os-release; echo "$PRETTY_NAME"' 2>/dev/null | tr -d '\r') || current="unknown system"
  own=$(in_box "$BOX_OWN_INSTALLS" 2>/dev/null) || own=""
  if cowork_installed 2>/dev/null; then had_qemu=1; fi

  echo "This replaces the container '$CONTAINER' ($current) with a new one (Ubuntu $UBUNTU_RELEASE)"
  echo "and installs the newest Claude Desktop in it. Quit Claude first."
  echo "Your settings, sign-in and files stay. Packages you installed in the container are lost."
  confirm_reinstall "$own" || { echo "Nothing was changed."; return 0; }

  # Make sure that a new container works before the old one is removed
  step "Checking that a new container can be created"
  local check="$CONTAINER-check"
  toolbox rm -f "$check" >/dev/null 2>&1 || true
  if ! toolbox -y create --distro ubuntu --release "$UBUNTU_RELEASE" "$check"; then
    toolbox rm -f "$check" >/dev/null 2>&1 || true
    die "Could not create a container with Ubuntu $UBUNTU_RELEASE. The old one was not changed."
  fi
  toolbox rm -f "$check" >/dev/null

  step "Removing the old container"
  toolbox rm -f "$CONTAINER" >/dev/null
  cmd_install
  if [[ $had_qemu -eq 1 ]]; then
    step "Installing QEMU again"
    in_box_logged 'sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -q install $1' "$COWORK_PACKAGES"
  fi
}

cmd_uninstall() {
  preflight
  local purge=0
  for a in "$@"; do [[ $a == --purge ]] && purge=1; done

  echo "This removes the container '$CONTAINER', the menu entry, the icons"
  echo "and the ai-desktop-box command."
  [[ $purge -eq 1 ]] && echo "--purge: also deletes your Claude settings in ~/.config/Claude."
  if [[ $COWORK_KVM_GROUP -eq 1 || $COWORK_VSOCK -eq 1 ]]; then
    echo "It also undoes the changes 'cowork' made on the host (needs sudo)."
  fi
  confirm "Continue?" || { echo "Aborted."; exit 0; }

  step "Uninstalling"
  remove_desktop_entry
  if container_exists; then
    toolbox rm -f "$CONTAINER" >/dev/null
    info "Removed container $CONTAINER"
  fi
  if [[ $COWORK_KVM_GROUP -eq 1 || $COWORK_VSOCK -eq 1 ]]; then
    undo_cowork
  fi
  rm -f "$CONFIG_FILE" "$LOG_FILE" "$REPORT_FILE"
  rm -rf "${XDG_CACHE_HOME:-$HOME/.cache}/ai-desktop-box"
  rmdir "$(dirname "$LOG_FILE")" 2>/dev/null || true
  [[ $purge -eq 1 ]] && rm -rf "$HOME/.config/Claude" && info "Removed ~/.config/Claude"
  rm -f "$BIN_FILE"
  step "Done"
  info "The Ubuntu Toolbox image is still cached. Remove it with 'podman image ls' and 'podman rmi <image>' if you like."
}

cowork_installed() {
  in_box 'dpkg-query -W -f="\${Status}" qemu-system-x86 2>/dev/null | grep "ok installed" >/dev/null'
}

cmd_cowork() {
  preflight
  require_container
  local action="" a
  for a in "$@"; do
    case "$a" in
      --install) action=install ;;
      --remove) action=remove ;;
      *) die "Unknown option for cowork: $a" ;;
    esac
  done
  case "$action" in
    install) cowork_install ;;
    remove)  cowork_remove ;;
    *)
      echo "Cowork lets Claude work on longer tasks, also with folders you share."
      echo
      echo "Pro, Max and Ultra: Cowork works without any setup. New tasks run in the cloud."
      echo "Team and Enterprise: tasks that run on this computer need a virtual machine"
      echo "(QEMU/KVM)."
      echo
      if cowork_installed; then
        echo "QEMU is installed in '$CONTAINER'."
        echo "Remove it with:  ai-desktop-box cowork --remove"
      else
        echo "QEMU is not installed in '$CONTAINER'."
        echo "If you need it:  ai-desktop-box cowork --install   (asks first)"
      fi
      ;;
  esac
}

# Asks before Cowork packages are installed or removed. $1: question.
# "d" lists the packages in CHANGES. Default is no.
confirm_cowork() {
  [[ $ASSUME_YES -eq 1 ]] && return 0
  local reply
  while true; do
    read -r -p "$1 [y]es / [d]iff (show changes) / [N]o: " reply || return 1
    case "$reply" in
      [Yy]) return 0 ;;
      [Dd])
        if [[ -n $CHANGES ]]; then
          show_container_changes
        else
          info "No package changes."
        fi
        ;;
      *) return 1 ;;
    esac
  done
}

cowork_remove() {
  # shellcheck disable=SC2086 # expanded inside the container
  CHANGES=$(in_box "$BOX_FORMAT"$'\n''sim=$(apt-get -s --autoremove remove $1)
    printf "%s\n" "$sim" | format_changes' "$COWORK_PACKAGES") \
    || die "Could not check which packages would be removed."
  CHANGES_KNOWN=1
  if [[ -z $CHANGES && $COWORK_KVM_GROUP -eq 0 && $COWORK_VSOCK -eq 0 ]]; then
    info "QEMU is not installed. Nothing to remove."
    return 0
  fi

  echo "This will:"
  if [[ -n $CHANGES ]]; then
    echo "  - remove QEMU and what only it needs from the container ($(grep -c . <<< "$CHANGES") packages)"
  fi
  if [[ $COWORK_KVM_GROUP -eq 1 || $COWORK_VSOCK -eq 1 ]]; then
    echo "  - undo the changes 'cowork --install' made on the HOST (needs sudo)"
  fi
  echo "Claude, your settings and your files stay as they are. Quit Claude first."
  confirm_cowork "Remove QEMU?" || { echo "Nothing was changed."; return 0; }

  if [[ -n $CHANGES ]]; then
    step "Removing QEMU from the container"
    start_log "cowork --remove"
    # shellcheck disable=SC2086
    in_box_logged 'sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -q --autoremove remove $1' "$COWORK_PACKAGES"
  fi
  if [[ $COWORK_KVM_GROUP -eq 1 || $COWORK_VSOCK -eq 1 ]]; then
    undo_cowork
    save_config
  fi
  step "Done"
}

cowork_install() {
  [[ $(uname -m) == x86_64 ]] || die "The Cowork setup in this script is only written for x86_64."

  [[ -e /dev/kvm ]] || die "/dev/kvm is missing. Enable Intel VT-x or AMD-V/SVM in your BIOS/UEFI first."

  info "Checking which packages are needed..."
  # shellcheck disable=SC2086 # expanded inside the container
  CHANGES=$(in_box "$BOX_FORMAT"$'\n''sudo apt-get -q update >/dev/null
    sim=$(apt-get -s install $1)
    printf "%s\n" "$sim" | format_changes' "$COWORK_PACKAGES") \
    || die "Could not check which packages would be installed."
  CHANGES_KNOWN=1

  # Fedora usually grants access to both devices already
  local need_kvm=0 need_vsock=0
  [[ -r /dev/kvm && -w /dev/kvm ]] || need_kvm=1
  [[ -w /dev/vhost-vsock ]] || need_vsock=1

  if [[ -z $CHANGES && $need_kvm -eq 0 && $need_vsock -eq 0 ]]; then
    info "QEMU is already installed. Nothing to do."
    return 0
  fi

  echo "You only need this for Cowork tasks that run on this computer (Team and"
  echo "Enterprise plans). On Pro, Max and Ultra, Cowork works without it."
  echo
  echo "This will:"
  if [[ -n $CHANGES ]]; then
    echo "  - install QEMU, OVMF and virtiofsd inside the container ($(grep -c . <<< "$CHANGES") packages)"
  fi
  [[ $need_kvm -eq 1 ]] && echo "  - add your user to the 'kvm' group on the HOST (copies the group to /etc/group if needed)"
  [[ $need_vsock -eq 1 ]] && echo "  - load the vhost_vsock kernel module on the HOST, now and at boot ($VSOCK_FILE)"
  if [[ $need_kvm -eq 0 && $need_vsock -eq 0 ]]; then
    echo "Your host already allows access to KVM, so nothing changes there."
  fi
  echo "The virtual machine is untested inside a Toolbox container."
  confirm_cowork "Install QEMU?" || { echo "Nothing was changed."; return 0; }

  step "Installing QEMU in the container"
  start_log "cowork --install"
  info "This can take a few minutes..."
  in_box_logged 'sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -q install $1' "$COWORK_PACKAGES"

  if [[ $need_kvm -eq 1 || $need_vsock -eq 1 ]]; then
    step "Configuring the host (needs sudo)"
  fi
  if [[ $need_kvm -eq 1 ]]; then
    if ! grep -q '^kvm:' /etc/group; then
      grep -E '^kvm:' /usr/lib/group | sudo tee -a /etc/group >/dev/null \
        || die "Could not find the kvm group."
    fi
    # Record only what this script changes, so uninstall doesn't undo anything else
    if ! id -nG "$USER" | grep -w kvm >/dev/null; then
      sudo usermod -aG kvm "$USER"
      COWORK_KVM_GROUP=1
      save_config
    fi
  fi
  if [[ $need_vsock -eq 1 ]]; then
    if [[ ! -e $VSOCK_FILE ]]; then
      echo vhost_vsock | sudo tee "$VSOCK_FILE" >/dev/null
      COWORK_VSOCK=1
      save_config
    fi
    sudo modprobe vhost_vsock
  fi

  step "Done"
  [[ $need_kvm -eq 1 ]] && info "Log out and back in, so that the new group applies."
  info "Check with 'ai-desktop-box status', then restart Claude and open Cowork."
}

cmd_status() {
  preflight
  printf 'ai-desktop-box %s\n' "$VERSION"
  printf 'Container:     %s (Ubuntu %s)\n' "$CONTAINER" "$UBUNTU_RELEASE"
  if ! container_exists; then
    echo "Installed:     no"
    return 0
  fi
  local ver
  ver=$(in_box "dpkg-query -W -f='\${Version}' claude-desktop 2>/dev/null || echo 'not installed'" | tr -d '\r')
  app_is_held && ver+=" (held, undo with: rollback --undo)"
  printf 'Claude app:    %s\n' "$ver"
  printf 'Menu entry:    %s\n' "$([[ -f $DESKTOP_FILE ]] && echo "$DESKTOP_FILE" || echo missing)"
  printf 'xdg-open:      %s\n' "$(in_box 'command -v xdg-open || echo missing' | tr -d '\r')"
  # KWallet, GNOME Keyring and oo7 all offer the same D-Bus service
  local keyring="not found, the sign-in may not be saved"
  if ! command -v busctl >/dev/null; then
    keyring="unknown"
  elif busctl --user --no-pager list 2>/dev/null | grep -F org.freedesktop.secrets >/dev/null; then
    keyring="ok"
  fi
  printf 'Desktop:       %s\n' "$(in_box 'echo "${XDG_CURRENT_DESKTOP:-unknown}"' | tr -d '\r')"
  printf 'Keyring:       %s\n' "$keyring"
  local kvm vsock
  kvm=$(in_box '[ -r /dev/kvm ] && [ -w /dev/kvm ] && echo ok || echo "no access"' | tr -d '\r')
  vsock=$(in_box '[ -w /dev/vhost-vsock ] && echo ok || echo "no access"' | tr -d '\r')
  printf 'Cowork:        %s (/dev/kvm %s, /dev/vhost-vsock %s)\n' \
    "$(cowork_installed && echo "QEMU installed" || echo "QEMU not installed, only needed on Team/Enterprise")" "$kvm" "$vsock"
}

# Removes personal details from standard input
redact() {
  local user host
  user=$(printf '%s' "${USER:-$(id -un)}" | sed 's/[][\.*^$/]/\\&/g')
  host=$(uname -n | sed 's/[][\.*^$/]/\\&/g')
  sed -E -e "s|(/var)?$(printf '%s' "$HOME" | sed 's/[][\.*^$|]/\\&/g')|~|g" \
      -e "s/\\b${user}\\b/<user>/g" -e "s/\\b${host:-localhost}\\b/<host>/g" \
      -e 's|://[^/@ ]+@|://<redacted>@|g' \
      -e 's/[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/<email>/g'
}

report_text() {
  # Works without preflight, because reports matter most when something is broken
  local os
  # shellcheck source=/dev/null
  os=$(. /etc/os-release 2>/dev/null; echo "${PRETTY_NAME:-unknown} ${IMAGE_VERSION:-${BUILD_ID:-}}")
  printf 'System:        %s\n' "$os"
  printf 'Kernel:        %s %s\n' "$(uname -r)" "$(uname -m)"
  printf 'Virtual:       %s\n' "$(systemd-detect-virt 2>/dev/null || true)"
  printf 'Session:       %s, %s\n' "${XDG_CURRENT_DESKTOP:-unknown}" "${XDG_SESSION_TYPE:-unknown}"
  printf 'Tools:         %s, %s\n' "$(toolbox --version 2>/dev/null || echo "no toolbox")" \
    "$(podman --version 2>/dev/null || echo "no podman")"
  printf 'Applied:       %s\n' "${APPLIED_VERSION:-never}"
  echo
  (cmd_status) 2>&1 || true
  printf 'Container OS:  %s\n' "$(in_box '. /etc/os-release; echo "$PRETTY_NAME"' 2>/dev/null || echo "not reachable")"
  echo
  if [[ -f $LOG_FILE ]]; then
    echo "Last lines of the log:"
    tail -n 40 "$LOG_FILE"
  else
    echo "No log file."
  fi
}

cmd_report() {
  mkdir -p "$(dirname "$REPORT_FILE")"
  report_text | redact > "$REPORT_FILE"
  cat "$REPORT_FILE"
  echo
  step "Report saved to $REPORT_FILE"
  info "Your user name, host name and home folder were replaced. Please read it before you share it."
  info "It contains nothing from the Claude app itself, such as chats or its logs."
  info "Report a problem: https://github.com/$GITHUB_REPO/issues/new/choose"
}

cmd_help() {
  cat <<EOF
ai-desktop-box $VERSION - Claude Desktop (beta) in an Ubuntu Toolbox container
UNOFFICIAL - not affiliated with Anthropic.

Usage: $(basename "$0") <command> [options]

Commands:
  install            Create the container, install Claude Desktop, add a menu entry
  update             Update the app and container (asks first, can show changes)
  self-update        Update only this script from GitHub (asks first)
  reinstall [UBUNTU] Rebuild the container, optionally with another Ubuntu release
  uninstall          Remove the container, menu entry and helpers
    --purge          ...and also delete your settings in ~/.config/Claude
  rollback [VERSION] Go back to the previous (or given) app version and stay there
    --list           ...show the available versions
    --undo           ...allow updates of the app again
  cowork             Explain Cowork and show whether QEMU is installed for it
    --install        ...install QEMU, only needed on Team and Enterprise plans
    --remove         ...remove QEMU again
  status             Show what is installed
  report             Collect details for a bug report, without personal data
  version            Print the script version
  help               Show this help

Options:
  -y, --yes          Don't ask for confirmation
  --verbose          Show the full output (it is always in the log file)

Environment:
  AI_DESKTOP_BOX_CONTAINER   Container name   (default: ai-desktop-box)
  AI_DESKTOP_BOX_RELEASE     Ubuntu release   (default: 26.04)
EOF
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------
main() {
  local cmd="${1:-help}"
  [[ $# -gt 0 ]] && shift
  local args=()
  for a in "$@"; do
    case "$a" in
      -y|--yes) ASSUME_YES=1 ;;
      --verbose) AI_DESKTOP_BOX_VERBOSE=1 ;;
      *) args+=("$a") ;;
    esac
  done

  case "$cmd" in
    install)   cmd_install ;;
    update)    cmd_update ;;
    self-update) cmd_self_update ;;
    uninstall) cmd_uninstall "${args[@]+"${args[@]}"}" ;;
    rollback)  cmd_rollback "${args[@]+"${args[@]}"}" ;;
    cowork)    cmd_cowork "${args[@]+"${args[@]}"}" ;;
    status)    cmd_status ;;
    report)    cmd_report ;;
    reinstall) cmd_reinstall "${args[@]+"${args[@]}"}" ;;
    version|--version|-v) echo "ai-desktop-box $VERSION" ;;
    help|--help|-h) cmd_help ;;
    *) cmd_help; echo; die "Unknown command: $cmd" ;;
  esac
}

main "$@"
