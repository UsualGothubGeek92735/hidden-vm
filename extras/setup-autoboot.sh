#!/usr/bin/env bash
# Install a systemd user path unit that boots the VM automatically
# whenever the vault gets mounted. Linux only.
set -euo pipefail

VAULT_DIR="${1:-$HOME/vault}"
LAUNCHER="${2:-launch-vm.sh}"
UNIT_DIR="$HOME/.config/systemd/user"
BIN_DIR="$HOME/.local/bin"

if [ ! -d "$VAULT_DIR" ] && [ ! -e /dev/mapper/vault ]; then
    echo "Note: $VAULT_DIR does not exist yet - installing anyway."
fi

command -v systemctl >/dev/null || { echo "systemd required"; exit 1; }
command -v flock >/dev/null || { echo "flock required (util-linux)"; exit 1; }

mkdir -p "$UNIT_DIR" "$BIN_DIR"

cat > "$BIN_DIR/vault-autoboot.sh" <<EOF
#!/usr/bin/env bash
# Runs when the vault gets mounted: boot the hidden VM once.
set -u
exec 9>/tmp/vault-autoboot.lock
flock -n 9 || exit 0
rm -f "$VAULT_DIR/mon.sock" "$VAULT_DIR/serial.log"
exec "$VAULT_DIR/$LAUNCHER"
EOF
chmod +x "$BIN_DIR/vault-autoboot.sh"

cat > "$UNIT_DIR/vault-autoboot.service" <<EOF
[Unit]
Description=Boot the hidden VM when the vault is mounted

[Service]
Type=simple
ExecStart=$BIN_DIR/vault-autoboot.sh
Environment=DISPLAY=:0
Environment=WAYLAND_DISPLAY=wayland-0
EOF

cat > "$UNIT_DIR/vault-autoboot.path" <<EOF
[Unit]
Description=Watch for the vault mount and start the hidden VM

[Path]
PathExists=$VAULT_DIR/$LAUNCHER
Unit=vault-autoboot.service

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now vault-autoboot.path
echo "Done. From now on, mounting $VAULT_DIR boots the VM automatically."
echo "Disable with: systemctl --user disable --now vault-autoboot.path"
