#!/usr/bin/env bash
# omarchy-vpn-manager installer
#
# Run from inside the repo (or after `omarchy plugin add`):
#   ./install.sh
#
# What it does:
#   1. checks/installs openvpn + networkmanager-openvpn (uses pkexec GUI prompt)
#   2. if not already installed as a plugin, symlinks this repo into
#      ~/.config/omarchy/plugins/vpn-manager
#   3. symlinks the CLI helper into ~/.local/bin
#   4. rescans plugins, enables the widget and places it in the bar

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ID="vpn-manager"
PLUGIN_DIR="$HOME/.config/omarchy/plugins/$PLUGIN_ID"

echo ">> Checking packages"
if ! command -v openvpn >/dev/null || ! pacman -Qq networkmanager-openvpn &>/dev/null; then
  echo "   Installing openvpn + networkmanager-openvpn (polkit prompt may appear)…"
  pkexec bash -c "pacman -S --needed --noconfirm openvpn networkmanager-openvpn"
else
  echo "   already installed"
fi

echo ">> Installing plugin into $PLUGIN_DIR"
if [[ -d $PLUGIN_DIR && ! -L $PLUGIN_DIR ]]; then
  echo "   real directory exists; leaving it alone (already installed?)"
elif [[ -L $PLUGIN_DIR ]]; then
  echo "   symlink already points to $(readlink "$PLUGIN_DIR")"
else
  ln -s "$REPO_DIR" "$PLUGIN_DIR"
fi

echo ">> CLI helper -> ~/.local/bin/omarchy-vpn-import"
mkdir -p ~/.local/bin
ln -sf "$REPO_DIR/omarchy-vpn-import" ~/.local/bin/omarchy-vpn-import

echo ">> Reloading shell plugins"
omarchy-shell shell rescanPlugins >/dev/null 2>&1 || true
sleep 1

echo ">> Enabling widget"
if omarchy-shell shell listPlugins 2>/dev/null | grep -q "\"id\":\"$PLUGIN_ID\""; then
  omarchy-shell shell enablePlugin "$PLUGIN_ID" true >/dev/null 2>&1 || \
    omarchy plugin enable "$PLUGIN_ID" >/dev/null 2>&1 || true
fi

echo ">> Placing widget in bar (right section)"
python3 - <<EOF
import json, os
p = os.path.expanduser('~/.config/omarchy/shell.json')
cfg = json.load(open(p))
right = [e['id'] for e in cfg['bar']['layout']['right']]
if '$PLUGIN_ID' not in right:
    # insert before the network widget if present, else append
    idx = next((i for i, e in enumerate(cfg['bar']['layout']['right']) if e['id'] == 'omarchy.network'), len(right))
    cfg['bar']['layout']['right'].insert(idx, {'id': '$PLUGIN_ID'})
json.dump(cfg, open(p, 'w'), indent=2)
print('   placed at position', idx)
EOF

omarchy restart shell 2>/dev/null || omarchy-shell shell reloadConfig >/dev/null 2>&1 || true
sleep 3
omarchy-shell vpn-manager.control status && echo ">> Installed successfully!" ||
  echo ">> Widget installed — look for the lock icon in the top bar."
