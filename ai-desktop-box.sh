#!/usr/bin/env bash
#
# ai-desktop-box - Run the official Claude Desktop for Linux (beta) on Fedora
# Atomic desktops (Kinoite, Silverblue, ...) inside an Ubuntu Toolbox container.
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

VERSION="1.0.0"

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

# Where this script is published (used by self-update and the update check)
GITHUB_REPO="MarkSierra/ai-desktop-box"
SCRIPT_URL="https://raw.githubusercontent.com/$GITHUB_REPO/main/ai-desktop-box.sh"

# Anthropic's APT repository and signing key (see Anthropic's Linux docs)
KEY_URL="https://downloads.claude.ai/claude-desktop/key.asc"
REPO_URL="https://downloads.claude.ai/claude-desktop/apt/stable"
KEY_FINGERPRINT="31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"

# Installed next to claude-desktop: keyring client library, sound, tray icon, sandbox and SSH for Claude
# Code, emoji font, and the portal-based xdg-open. "update" adds missing ones.
EXTRA_PACKAGES="libsecret-1-0 libasound2t64 libayatana-appindicator3-1 bubblewrap socat openssh-client fonts-noto-color-emoji flatpak-xdg-utils"

# Files created on the host
APPS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
ICONS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/icons"
DESKTOP_FILE="$APPS_DIR/$CONTAINER.desktop"
BIN_FILE="$HOME/.local/bin/ai-desktop-box"

ASSUME_YES=0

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

container_exists() {
  podman container exists "$CONTAINER" 2>/dev/null
}

# Run a command string inside the container. Extra arguments become $1, $2, ...
in_box() {
  local script="$1"; shift
  toolbox run -c "$CONTAINER" bash -c "set -euo pipefail; $script" ai-desktop-box "$@"
}

preflight() {
  [[ $EUID -ne 0 ]] || die "Do not run this script as root or with sudo."
  if [[ -e /run/.containerenv || -e /run/.toolboxenv ]]; then
    die "Run this script on the host, not inside a container."
  fi
  command -v toolbox >/dev/null || die "toolbox is not installed. This script targets Fedora Atomic desktops."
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

echo "    Updating container packages..."
$APT update
$APT upgrade
$APT install curl gnupg ca-certificates

echo "    Downloading and verifying Anthropic's signing key..."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "$1" -o "$tmp/key.asc"
fpr=$(GNUPGHOME="$tmp" gpg --batch --quiet --show-keys --with-colons "$tmp/key.asc" \
      | awk -F: '$1=="fpr" {print $10; exit}')
if [ "$fpr" != "$3" ]; then
  echo "    Key fingerprint mismatch!" >&2
  echo "    expected: $3" >&2
  echo "    got:      ${fpr:-<none>}" >&2
  exit 1
fi
echo "    Fingerprint OK: $fpr"
sudo install -m 0644 "$tmp/key.asc" /usr/share/keyrings/claude-desktop-archive-keyring.asc

echo "    Adding Anthropic's APT repository..."
echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/claude-desktop-archive-keyring.asc] $2 stable main" \
  | sudo tee /etc/apt/sources.list.d/claude-desktop.list >/dev/null

echo "    Installing claude-desktop..."
$APT update
# Skip recommends: QEMU (Cowork only) and gnome-keyring (conflicts with KWallet)
$APT install --no-install-recommends claude-desktop
$APT install $4

echo "    Routing links to the host's default browser..."
for f in xdg-open xdg-email; do
  p=$(dpkg -L flatpak-xdg-utils | grep "/$f\$" | head -n1 || true)
  if [ -n "$p" ]; then
    sudo ln -sf "$p" "/usr/local/bin/$f"
  else
    echo "    Could not find $f in flatpak-xdg-utils; links may not open." >&2
  fi
done
EOS

# Simulates what BOX_PROVISION and BOX_CLEANUP would do and prints one line per
# package. Only refreshes the package lists. Argument: $1 extra packages
read -r -d '' BOX_PREVIEW <<'EOS' || true
export LC_ALL=C
sudo apt-get -q update >/dev/null
sim=$(apt-get -s upgrade &&
      apt-get -s --no-install-recommends install claude-desktop &&
      apt-get -s install curl gnupg ca-certificates $1 &&
      apt-get -s autoremove)
printf '%s\n' "$sim" | awk '
  ($1 != "Inst" && $1 != "Remv") || seen[$1 $2]++ { next }
  $1 == "Remv" { printf "  - %s %s (removed)\n", $2, substr($3, 2, length($3) - 2); next }
  $3 ~ /^\[/   { printf "  ~ %s %s -> %s\n", $2, substr($3, 2, length($3) - 2), substr($4, 2); next }
               { printf "  + %s %s (new)\n", $2, substr($3, 2) }'
EOS

read -r -d '' BOX_CLEANUP <<'EOS' || true
sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -q autoremove
sudo apt-get clean
EOS

# --------------------------------------------------------------------------
# Host side: menu entry and icons
# --------------------------------------------------------------------------
install_desktop_entry() {
  step "Creating the application menu entry"
  mkdir -p "$APPS_DIR" "$ICONS_DIR"

  local src
  src=$(in_box 'dpkg -L claude-desktop | grep -E "^/usr/share/applications/.*\.desktop$" | head -n1' | tr -d '\r')
  [[ -n $src ]] || die "Could not find the app's .desktop file inside the container."
  info "Found $src"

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

  install -m 0644 "$tmp" "$DESKTOP_FILE"
  rm -f "$tmp"
  command -v update-desktop-database >/dev/null && update-desktop-database "$APPS_DIR" 2>/dev/null || true
  info "Menu entry: $DESKTOP_FILE"
}

remove_desktop_entry() {
  if [[ -f $DESKTOP_FILE ]]; then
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
  mkdir -p "$(dirname "$BIN_FILE")" "$(dirname "$CONFIG_FILE")"
  local self
  self=$(readlink -f "${BASH_SOURCE[0]}")
  if [[ ! -f $self ]]; then
    warn "Not running from a file, so the ai-desktop-box command was not installed."
  elif [[ $self != "$(readlink -f "$BIN_FILE" 2>/dev/null || true)" ]]; then
    install -m 0755 "$self" "$BIN_FILE"
  fi
  printf 'AI_DESKTOP_BOX_CONTAINER=%q\nAI_DESKTOP_BOX_RELEASE=%q\n' "$CONTAINER" "$UBUNTU_RELEASE" > "$CONFIG_FILE"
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
  in_box "$BOX_PROVISION" "$KEY_URL" "$REPO_URL" "$KEY_FINGERPRINT" "$EXTRA_PACKAGES"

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
  if [[ $ASSUME_YES -eq 0 && -t 0 ]] && ! confirm_container_update; then
    info "The app and container were not changed."
    return 0
  fi
  step "Updating '$CONTAINER'"
  in_box "$BOX_PROVISION" "$KEY_URL" "$REPO_URL" "$KEY_FINGERPRINT" "$EXTRA_PACKAGES"
  in_box "$BOX_CLEANUP"
  install_desktop_entry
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

# Shows what an update would change in the container, without changing it
show_container_changes() {
  local changes
  info "Checking for changes in '$CONTAINER'..."
  if ! changes=$(in_box "$BOX_PREVIEW" "$EXTRA_PACKAGES"); then
    warn "Could not check for package changes."
  elif [[ -z $changes ]]; then
    info "All packages are up to date."
  else
    # Long lists open in a pager, short ones are printed directly
    if [[ -t 1 ]] && command -v less >/dev/null; then
      printf '%s\n' "$changes" | less -FX || true
    else
      printf '%s\n' "$changes"
    fi
  fi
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
  info "Changelog: https://github.com/$GITHUB_REPO/blob/main/CHANGELOG.md"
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

cmd_uninstall() {
  preflight
  local purge=0
  for a in "$@"; do [[ $a == --purge ]] && purge=1; done

  echo "This removes the container '$CONTAINER', the menu entry, the icons"
  echo "and the ai-desktop-box command."
  [[ $purge -eq 1 ]] && echo "--purge: also deletes your Claude settings in ~/.config/Claude."
  confirm "Continue?" || { echo "Aborted."; exit 0; }

  step "Uninstalling"
  remove_desktop_entry
  if container_exists; then
    toolbox rm -f "$CONTAINER" >/dev/null
    info "Removed container $CONTAINER"
  fi
  rm -f "$CONFIG_FILE"
  [[ $purge -eq 1 ]] && rm -rf "$HOME/.config/Claude" && info "Removed ~/.config/Claude"
  rm -f "$BIN_FILE"
  step "Done"
  info "The Ubuntu Toolbox image is still cached. Remove it with 'podman image ls' and 'podman rmi <image>' if you like."
}

cmd_cowork() {
  preflight
  require_container
  [[ $(uname -m) == x86_64 ]] || die "The Cowork setup in this script is only written for x86_64."

  cat <<EOF
Cowork runs tasks in a local virtual machine (QEMU/KVM). This will:
  - install QEMU, OVMF and virtiofsd inside the container
  - add your user to the 'kvm' group on the HOST (copies the group to /etc/group if needed)
  - load the vhost_vsock kernel module on the HOST, now and at boot
                                 (/etc/modules-load.d/vhost_vsock.conf)
Cowork inside a Toolbox container is not guaranteed to work.
EOF
  confirm "Make these changes?" || { echo "Aborted."; exit 0; }

  [[ -e /dev/kvm ]] || die "/dev/kvm is missing. Enable Intel VT-x or AMD-V/SVM in your BIOS/UEFI first."

  step "Installing QEMU in the container"
  in_box 'sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -q install qemu-system-x86 ovmf virtiofsd'

  step "Configuring the host (needs sudo)"
  if ! grep -q '^kvm:' /etc/group; then
    grep -E '^kvm:' /usr/lib/group | sudo tee -a /etc/group >/dev/null \
      || die "Could not find the kvm group."
  fi
  sudo usermod -aG kvm "$USER"
  echo vhost_vsock | sudo tee /etc/modules-load.d/vhost_vsock.conf >/dev/null
  sudo modprobe vhost_vsock

  step "Done"
  info "Log out and back in, then check with: ai-desktop-box status"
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
  printf 'Claude app:    %s\n' "$ver"
  printf 'Menu entry:    %s\n' "$([[ -f $DESKTOP_FILE ]] && echo "$DESKTOP_FILE" || echo missing)"
  printf 'xdg-open:      %s\n' "$(in_box 'command -v xdg-open || echo missing' | tr -d '\r')"
  local kvm vsock
  kvm=$(in_box '[ -r /dev/kvm ] && [ -w /dev/kvm ] && echo ok || echo "no access"' | tr -d '\r')
  vsock=$(in_box '[ -w /dev/vhost-vsock ] && echo ok || echo "no access"' | tr -d '\r')
  printf 'Cowork (KVM):  /dev/kvm %s, /dev/vhost-vsock %s\n' "$kvm" "$vsock"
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
  uninstall          Remove the container, menu entry and helpers
    --purge          ...and also delete your settings in ~/.config/Claude
  cowork             Optional: set up Cowork (changes the host, asks first)
  status             Show what is installed
  version            Print the script version
  help               Show this help

Options:
  -y, --yes          Don't ask for confirmation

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
      *) args+=("$a") ;;
    esac
  done

  case "$cmd" in
    install)   cmd_install ;;
    update)    cmd_update ;;
    self-update) cmd_self_update ;;
    uninstall) cmd_uninstall "${args[@]+"${args[@]}"}" ;;
    cowork)    cmd_cowork ;;
    status)    cmd_status ;;
    version|--version|-v) echo "ai-desktop-box $VERSION" ;;
    help|--help|-h) cmd_help ;;
    *) cmd_help; echo; die "Unknown command: $cmd" ;;
  esac
}

main "$@"
