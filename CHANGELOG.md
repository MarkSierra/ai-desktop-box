# Changelog

All notable changes to this project are documented here.
This project uses [Semantic Versioning](https://semver.org/).

## [1.2.0] - 2026-12-29

### Added

- `report`: collects details for a bug report and removes your user name, host name and home folder
- `reinstall`: rebuilds the container, optionally with another Ubuntu release. It checks that a new container works before it removes the old one, and lists what you installed yourself
- Weekly automatic installation test and forms for issues on GitHub

## [1.1.5] - 2026-12-28

### Fixed

- Missing text in the app, for example on the sign-in button, on systems with several containers. They share one font cache in the home folder, so the app now uses its own

## [1.1.4] - 2026-12-28

### Changed

- Clarified that Cowork needs no setup on Pro, Max and Ultra plans, because new tasks run in the cloud there. QEMU is only needed for tasks that run on your computer (Team and Enterprise). If you installed it without needing it, run `ai-desktop-box cowork --remove`

## [1.1.3] - 2026-12-28

### Added

- `cowork --remove`: removes QEMU from the container and undoes the host changes made by `cowork --install`

### Changed

- `cowork` without an option only shows whether Cowork is set up. Use `cowork --install` to set it up. Both `--install` and `--remove` can list the packages before you decide
- `status` shows whether QEMU is installed

## [1.1.2] - 2026-12-28

### Added

- COSMIC, Sway and other desktops that Electron doesn't recognize: the app now uses the host's keyring there, too
- `status` shows the desktop and whether a keyring is available
- README: list of supported Fedora Atomic Desktops

## [1.1.1] - 2026-12-28

### Changed

- Much shorter output; the full output goes to `~/.local/state/ai-desktop-box/last.log`, and `--verbose` shows it directly
- The menu entry now has the same file name as in Anthropic's package (`com.anthropic.Claude.desktop`), so that desktops can match the window to it. The old entry is removed; if you pinned Claude to your taskbar, you may have to pin it again

## [1.1.0] - 2026-12-28

### Added

- `rollback`: goes back to the previous or a given app version and holds it there; `--list` and `--undo`
- `uninstall` also undoes the host changes made by `cowork`
- Automatic checks and releases on GitHub

### Changed

- `update` checks for changes first, shows how many packages would change, and doesn't ask when everything is up to date
- `update` and `self-update` only offer published releases, not the development state
- `cowork` leaves the host alone if it already has access to KVM

## [1.0.0] - 2026-12-28

### Added

- `install`: creates an Ubuntu 26.04 Toolbx container, verifies Anthropic's signing key fingerprint, installs `claude-desktop` from Anthropic's official APT repository, creates the menu entry and icons
- Selected recommended packages (sound, tray icon, sandbox and SSH for Claude Code) plus emoji font, without `gnome-keyring` and QEMU
- GNOME: `libsecret-1-0` for the host keyring, a tray icon reminder after `install`, and a README section (untested)
- Portal-based `xdg-open` and `xdg-email`, so links open on the host
- `update`: asks first, can list every package that would change, then updates the app and container and applies packages and settings added in newer script versions
- `update` and `self-update` check GitHub for a newer script version, can show the changes, and only replace the script after you agree. `self-update` leaves the container alone unless you say yes to that too
- `uninstall` with optional `--purge`
- `cowork`: optional Cowork setup with confirmation
- `status` and `version`
