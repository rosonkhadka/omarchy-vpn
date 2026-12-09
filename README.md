# omarchy-vpn-manager

An OpenVPN manager for [Omarchy](https://omarchy.org/) — a bar widget + panel
UI built on NetworkManager's OpenVPN plugin. Works like the OpenVPN GUI on
Windows: import `.ovpn` profiles, connect/disconnect, manage credentials.

![widget] lock icon in the Omarchy top bar, bright when a VPN is active.

## Features

- **Bar widget**: status icon; left-click opens the panel, right-click toggles
- **Import from UI** — pick any `.ovpn` on disk via the built-in file browser,
  give it a custom name, optionally fill username / password / private-key password
- **Profiles vault** — each profile is stored at
  `~/.local/share/omarchy/vpn/<ProfileName>/profile.ovpn`; the path is shown in the panel
- **Add / delete profiles** with click-twice delete confirmation
- **Re-import = replace**: importing a name that already exists removes the old
  NetworkManager connection(s) first, so re-importing never piles up duplicate
  connections (which would make `nmcli` name lookups ambiguous and print a
  "There is another connection with the name …" warning)
- **Credentials editor** per profile (collapsed by default)
- Profiles are managed through **NetworkManager** (connections survive reboots);
  the password / private-key password are kept in the profile folder
  (`~/.local/share/omarchy/vpn/<Name>/`, mode 600) and handed to `nmcli` via a
  `passwd-file` on connect, so no GUI secret agent is required
- Auto-fixes common OpenVPN/NM pain:
  - strips external `auth-user-pass <file>` credential-file references
  - sets `password-flags`/`cert-pass-flags` so connect works headlessly without
    a secret agent (secrets supplied at activation)
  - `challenge-response-flags = 2` (no interactive OTP prompt on OTP-less servers)
  - legacy TLS options (`tls-version-min 1.0`, `SECLEVEL=0`) for older servers
    (MikroTik/RouterOS, old pfSense…)
  - hyphenated nm-openvpn naming (`cert-pass`, not `certpass`)
- CLI control over IPC (see below)

## Requirements

- Omarchy (or any Hyprland+Quickshell setup using the omarchy-shell plugin system)
- `openvpn` and `networkmanager-openvpn`
- NetworkManager running

## Install

```bash
# 1. Packages (needs sudo once):
sudo pacman -S --needed openvpn networkmanager-openvpn

# 2. Install the plugin:
omarchy plugin add https://github.com/rosonkhadka/omarchy-vpn.git --enable

# 3. Optional: CLI helper
ln -sf ~/.config/omarchy/plugins/vpn-manager/omarchy-vpn-import ~/.local/bin/
```

The widget appears in the right section of the top bar. Move it with:

```bash
omarchy bar move vpn-manager --before omarchy.network
```

## Usage

### Panel

| Action | Result |
|---|---|
| Left-click lock icon | open/close panel |
| Right-click lock icon | toggle selected profile |
| `+ ADD PROFILE` | pick a `.ovpn`, name it, add credentials |
| Click a profile row | select it |
| Connect / Disconnect button | activate/deactivate that profile |
| Delete → Confirm? | remove profile (vault dir + NM connection) |
| EDIT CREDENTIALS · NAME | expand username/password/key-password editor |
| `t` key inside panel | toggle connection |

### CLI / IPC

```bash
omarchy-shell vpn-manager.control status
omarchy-shell vpn-manager.control connect
omarchy-shell vpn-manager.control disconnect
omarchy-shell vpn-manager.control toggleVpn
omarchy-shell vpn-manager.control refresh
omarchy-shell vpn-manager.control selectProfile 'My VPN'
omarchy-shell vpn-manager.control importProfile '/path/file.ovpn' 'My VPN' user pass keypass
omarchy-shell vpn-manager.control deleteProfile 'My VPN'
```

Or import from a terminal:

```bash
omarchy-vpn-import ~/path/to/config.ovpn [username] [password] [key-password]
```

## How it works

```
~/.local/share/omarchy/vpn/<ProfileName>/profile.ovpn   <- your .ovpn copies
~/.local/share/omarchy/vpn/<ProfileName>/password       <- optional, mode 600
~/.local/share/omarchy/vpn/<ProfileName>/cert-pass      <- optional, mode 600
        |
        v  nmcli connection import type openvpn file ...
/etc/NetworkManager/system-connections/<ProfileName>    <- connection (network config)
        |
        v  nmcli --wait 45 connection up <name> passwd-file <tmp>   (secrets in)
OpenVPN tunnel (tun0)
```

The widget polls `nmcli` every 10 s to sync state; connect/disconnect use
polkit permissions granted to active local sessions — no sudo needed at runtime.
Secrets typed into the panel are written into the NM connection file
(root-readable only).

Plugin structure (Omarchy third-party plugin contract):

| File | Role |
|---|---|
| `manifest.json` | declares kind `bar-widget`, id `vpn-manager`, settings schema |
| `Panel.qml` | bar icon + panel UI (profiles, add-flow, file browser, credentials) |
| `Service.qml` | backend: nmcli process orchestration, vault management, state |
| `omarchy-vpn-import` | optional CLI importer |

## Uninstall

```bash
omarchy plugin remove vpn-manager
sudo pacman -Rns networkmanager-openvpn openvpn   # optional
rm -rf ~/.local/share/omarchy/vpn                  # removes profile vaults
```

## License

MIT
