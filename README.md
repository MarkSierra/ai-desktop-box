# ai-desktop-box

Run **Claude Desktop for Linux (beta)** on **Linux systems with [Toolbx](https://containertoolbx.org/)**, inside an Ubuntu container. Made for immutable systems such as Fedora Kinoite, Silverblue or KDE Linux: you get a normal application menu entry, and no packages are installed on your host.

> **Unofficial.** This project is not affiliated with, endorsed by or supported by Anthropic. "Claude" is a trademark of Anthropic.
> The script does **not** repackage or redistribute the app. It installs the official `claude-desktop` package directly from Anthropic's APT repository and verifies Anthropic's signing key fingerprint.

## Quick install

One command, no `sudo` on your host:

```bash
curl -fsSL https://marksierra.github.io/ai-desktop-box/install.sh | bash
```

Then start **Claude** from your application menu. Should work on any Linux system with `toolbox`, see [what has been tested](#supported-systems). Prefer to read the script before you run it? See [Install step by step](#install-step-by-step).

## Why?

Anthropic ships Claude Desktop for Linux as a `.deb` package for Ubuntu and Debian. Immutable systems such as the Fedora Atomic desktops can't install `.deb` packages, and changing the host isn't an option either. Toolbx gives you an Ubuntu environment that shares your home folder, display and session with the host, so the app runs as if it were installed natively.

## What you get

- Claude Desktop from Anthropic's official repository, kept up to date with `apt`
- A menu entry with icon and the quick actions "New Chat", "New Claude Code Session" and "New Window"
- Browser sign-in that hands back to the app (`claude://` links)
- Links in the app open in your **host's** default browser
- Tray icon, sound, emoji
- One command to update everything: `ai-desktop-box update`
- Cowork with folders from your home folder (see below)

## Requirements

- A Linux system with `toolbox` and `podman` (see [Supported systems](#supported-systems))
- x86_64 or arm64 (tested on x86_64 only)
- A paid Claude plan to use Claude Code and Cowork (chat works on any plan)

## Install step by step

Download the script, read it, then run it (the [quick install](#quick-install) does the same without the reading, and leaves no downloaded file behind):

```bash
curl -fsSLO https://github.com/MarkSierra/ai-desktop-box/releases/latest/download/ai-desktop-box.sh
less ai-desktop-box.sh
bash ai-desktop-box.sh install
```

The script:

1. Creates a Toolbx container named `ai-desktop-box` (Ubuntu 26.04)
2. Updates it, downloads Anthropic's signing key and **aborts if the fingerprint isn't** `31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE`
3. Adds Anthropic's APT repository and installs `claude-desktop`
4. Installs a portal-based `xdg-open`, so links open in your host browser
5. Creates the menu entry and copies the icons
6. Installs itself as `~/.local/bin/ai-desktop-box`

Then start **Claude** from your application menu. If it doesn't show up yet, log out and back in.

You can save the downloaded script anywhere (for example in `~/Downloads`). The installer copies it to `~/.local/bin/ai-desktop-box`, so **you can delete the downloaded file afterwards** and use the `ai-desktop-box` command from then on. If your terminal does not find the command, `~/.local/bin` is not on your `PATH`; use the full path or add it.

## Usage

| Command | What it does |
|---|---|
| `ai-desktop-box install` | Install (safe to run again, reuses an existing container) |
| `ai-desktop-box update` | Update the app and container (asks first), and apply any changes from a newer script version |
| `ai-desktop-box self-update` | Update only this script from GitHub (asks first) |
| `ai-desktop-box rollback` | Go back to the previous app version and stay there (see below) |
| `ai-desktop-box status` | Show the installed app version and setup status |
| `ai-desktop-box cowork` | Explain Cowork and show whether QEMU is installed for it (see below). `--install` and `--remove` change that |
| `ai-desktop-box reinstall` | Rebuild the container, for example if it is broken. `reinstall 26.04` also picks the Ubuntu release. Settings and sign-in stay |
| `ai-desktop-box report` | Collect details for a bug report, without your user name, host name or home folder |
| `ai-desktop-box uninstall` | Remove the container, menu entry, icons and helpers, and undo host changes made by `cowork` |
| `ai-desktop-box uninstall --purge` | …and also delete your Claude settings in `~/.config/Claude` |
| `ai-desktop-box version` | Print the script version |

Add `-y` to skip confirmation prompts and `--verbose` to see the full output. The full output of the last run is also in `~/.local/state/ai-desktop-box/last.log`.

The app does not update itself on Linux. Run `ai-desktop-box update` from time to time. It first checks what would change. If everything is up to date, it says so and stops. Otherwise it asks:

- `y` updates the app and container
- `d` lists every package that would change, with old and new version, then asks again
- `n` (default) changes nothing

### Going back to an older app version

Claude Desktop for Linux is in beta. If an update breaks something:

```bash
ai-desktop-box rollback
```

This installs the version you had before the last update (or the next older one in Anthropic's repository) and holds it there, so `update` won't replace it. Everything else in the container still gets updates.

- `ai-desktop-box rollback --list` shows the available versions
- `ai-desktop-box rollback VERSION` installs a specific one
- `ai-desktop-box rollback --undo` allows updates of the app again

Your settings in `~/.config/Claude` are not rolled back. An older app version might not understand settings written by a newer one.

### Updating ai-desktop-box itself

`ai-desktop-box update` also checks GitHub for a newer release of this script. If there is one, you decide:

- `y` replaces the script, then continues the update with the new version
- `d` shows exactly what changed, then asks again
- `n` (default) keeps your version and continues with the app and container

The script is never replaced without your consent. With `-y`, `ai-desktop-box update` updates the app and container without asking, but only prints a notice about a new script version.

To update only the script, run `ai-desktop-box self-update`. It asks the same question, and afterwards asks separately whether to update the app and container too. With `-y` it replaces the script and leaves the container alone.

The next `ai-desktop-box update` applies anything a new version adds (for example extra packages) to your existing container. You never need to uninstall first. See the [changelog](CHANGELOG.md).

### Settings

| Variable | Default | |
|---|---|---|
| `AI_DESKTOP_BOX_CONTAINER` | `ai-desktop-box` | Container name |
| `AI_DESKTOP_BOX_RELEASE` | `26.04` | Ubuntu release for the container |

Example: `AI_DESKTOP_BOX_RELEASE=24.04 bash ai-desktop-box.sh install`. Your choice is saved in `~/.config/ai-desktop-box.conf`.

## Supported systems

It should work on any Linux system with `toolbox`. This is what has been tested so far:

| System | Status |
|---|---|
| Fedora Kinoite | Tested |
| KDE Linux | Tested in a virtual machine |
| Fedora Silverblue | Tested in a virtual machine. The tray icon needs an extension |
| GNOME OS | Tested in a virtual machine. The tray icon needs an extension |
| Other systems with `toolbox` | Untested |

If you use an untested one, please [tell us whether it works](https://github.com/MarkSierra/ai-desktop-box/issues/new?template=tested-system.yml).

Every week, an [automatic test](https://github.com/MarkSierra/ai-desktop-box/actions/workflows/install-test.yml) also installs the app from Anthropic's repository in fresh containers, on x86_64 and arm64.

**Tray icon on GNOME:** GNOME doesn't show tray icons by default. Install the [AppIndicator Support](https://extensions.gnome.org/extension/615/appindicator-support/) extension to see Claude's icon. Without it, closing the window may leave the app running with no visible way to quit it. The installer prints a reminder but doesn't install the extension for you.

**Keyring:** The app stores its sign-in in the keyring that runs on your host (KWallet, GNOME Keyring or oo7). Don't install another one in the container, because the two could compete. Electron, which the app is built on, only recognizes some desktops by name and uses no real keyring on the others. That's why the script adds a small wrapper in the container (`/usr/local/bin/claude-desktop`) that points the app to your keyring on COSMIC, Sway and other unrecognized desktops.

## Cowork

**Pro, Max and Ultra:** Cowork works without any extra setup. Since October 2026, [new tasks on these plans run in the cloud](https://support.claude.com/en/articles/15520349-use-claude-cowork-on-web-desktop-and-mobile). Claude can still read and write folders that you share in the app. Pick folders inside your home folder, because that's what the container can see. Tested on Kinoite with a Pro plan.

**Team and Enterprise:** Tasks that run on your computer need a virtual machine (KVM). `ai-desktop-box cowork --install` installs QEMU in the container. This is **untested** inside a Toolbx container and may not work. Fedora usually grants access to KVM already, and then nothing changes on the host. Only if access is missing, it also makes these changes on the **host**, after asking you:

- adds your user to the `kvm` group (copies the group from `/usr/lib/group` to `/etc/group` if needed); log out and back in afterwards
- loads the `vhost_vsock` kernel module now and at boot (`/etc/modules-load.d/vhost_vsock.conf`)

`ai-desktop-box cowork --remove` removes QEMU again and undoes the host changes that `--install` made. `ai-desktop-box uninstall` does so, too.

## What it changes on your system

On the host, only files in your home folder:

- `~/.local/share/applications/com.anthropic.Claude.desktop` (the name comes from Anthropic's package)
- the app's icons in `~/.local/share/icons/hicolor/`
- `~/.local/bin/ai-desktop-box`
- `~/.config/ai-desktop-box.conf`
- `~/.local/state/ai-desktop-box/last.log`

The app's font cache is in `~/.cache/ai-desktop-box`. The app stores its settings in `~/.config/Claude`, as it would on any Linux system. Everything else lives inside the container. `ai-desktop-box cowork --install` is the only command that may change system files, and only after asking.

## Known limitations

- Claude Desktop for Linux is in **beta**. Computer Use and dictation are not available on Linux.
- Local Claude Code sessions only see the tools installed **inside the container**. Install more with `toolbox enter ai-desktop-box` and `sudo apt install …`.
- Files you open by double-click (`.mcpb`, `.skill`) must be in your home folder, because that's what the container can see.

## Troubleshooting

**Sign-in isn't remembered:** Run `ai-desktop-box status` and check that `Keyring` says `ok`, and make sure the keyring is unlocked. The app stores its sign-in there. The script deliberately doesn't install `gnome-keyring` in the container, because it conflicts with KWallet.

**Links don't open:** Run `ai-desktop-box status` and check that `xdg-open` points to `/usr/local/bin/xdg-open`. If not, run `ai-desktop-box install` again.

**Text is missing, for example on buttons:** Containers share the font cache in your home folder, and an outdated one can make text invisible. Version 1.1.5 and newer give the app its own font cache. Run `ai-desktop-box self-update` and `ai-desktop-box update`, then restart Claude.

**Container creation fails:** Your Toolbx version may not offer an Ubuntu 26.04 image yet. Use `AI_DESKTOP_BOX_RELEASE=24.04 bash ai-desktop-box.sh install`.

**Removing the cached Ubuntu image:** After uninstalling, `podman image ls` shows the cached `ubuntu-toolbox` image; remove it with `podman rmi <image>`.

## Contact

Questions, problems or concerns about this project? Please [open an issue](https://github.com/MarkSierra/ai-desktop-box/issues). If something doesn't work, add the output of `ai-desktop-box report`.

## License

[MIT](LICENSE)
