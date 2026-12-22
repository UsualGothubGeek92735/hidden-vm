#!/usr/bin/env bash
# Install a systemd user service that boots the hidden VM automatically
# whenever the vault gets mounted (Linux only, no root needed).
#
# Why polling instead of a systemd .path unit? inotify watches are placed on
# the directory inode that existed before the mount - events inside the newly
# mounted filesystem never reach them, so PathExists= silently never fires
# after `mount`. A 5-second poll is boring and always works.
set -euo pipefail

VAULT_DIR="${1:-$HOME/vault}"
UNIT_DIR="$HOME/.config/systemd/user"
BIN_DIR="$HOME/.local/bin"

command -v systemctl >/dev/null || { echo "systemd required"; exit 1; }
command -v flock >/dev/null || { echo "flock required (util-linux)"; exit 1; }

mkdir -p "$UNIT_DIR" "$BIN_DIR"

cat > "$BIN_DIR/vault-autoboot.sh" <<EOF
#!/usr/bin/env bash
# Boots the hidden VM once per vault mount.
set -u
VAULT="$VAULT_DIR"
MARKER="/tmp/vault-autoboot.last"

pick_launcher() {
    if [ -x "\$VAULT/launch-vm.sh" ]; then echo "\$VAULT/launch-vm.sh"
    elif [ -x "\$VAULT/windows/launch-vm.sh" ]; then echo "\$VAULT/windows/launch-vm.sh"
    elif [ -x "\$VAULT/windows/launch-windows.sh" ]; then echo "\$VAULT/windows/launch-windows.sh"
    fi
}

while true; do
    if mountpoint -q "\$VAULT" 2>/dev/null; then
        mid=\$(findmnt -n -o ID --target "\$VAULT" 2>/dev/null || echo "?")
        if [ "\$(cat "\$MARKER" 2>/dev/null)" != "\$mid" ]; then
            echo "\$mid" > "\$MARKER"
            LAUNCHER="\$(pick_launcher)"
            if [ -n "\$LAUNCHER" ] && ! pgrep -f "qemu-system-a" >/dev/null; then
                exec 9>/tmp/vault-autoboot.lock
                if flock -n 9; then
                    rm -f "\$VAULT"/windows/mon.sock "\$VAULT"/windows/serial.log
                    ( cd "\$(dirname "\$LAUNCHER")" && "\$LAUNCHER" ) || true
                fi
                exec 9>&-
            fi
        fi
    else
        rm -f "\$MARKER"
    fi
    sleep 5
done
EOF
chmod +x "$BIN_DIR/vault-autoboot.sh"

cat > "$UNIT_DIR/vault-autoboot.service" <<EOF
[Unit]
Description=Boot the hidden VM when the vault is mounted

[Service]
ExecStart=$BIN_DIR/vault-autoboot.sh
Restart=always
RestartSec=5
Environment=DISPLAY=:0
Environment=WAYLAND_DISPLAY=wayland-0

[Install]
WantedBy=default.target
EOF

# retire the old, broken path-unit install if present
if [ -f "$UNIT_DIR/vault-autoboot.path" ]; then
    systemctl --user disable --now vault-autoboot.path 2>/dev/null || true
    rm -f "$UNIT_DIR/vault-autoboot.path"
fi

systemctl --user daemon-reload
systemctl --user enable --now vault-autoboot.service
echo "Done. Mounting $VAULT_DIR boots the VM automatically."
echo "Disable with: systemctl --user disable --now vault-autoboot.service"
