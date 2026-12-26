#!/usr/bin/env bash
# hidden-vm installer - a whole computer hidden inside a *.mp4 file
# https://github.com/UsualGothubGeek92735/hidden-vm
set -euo pipefail

VERSION="0.15.4"
STATE_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hidden-vm"
CONF="$STATE_DIR/settings.conf"
DEFAULT_CONTAINER="$HOME/holiday.mp4"
DEFAULT_SIZE="40G"
VIRTIO_URL="https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/latest-virtio/virtio-win.iso"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---------------------------------------------------------------- utilities
msg()  { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

# Keyboard-navigable selector: a/d (or arrow keys) to move, Enter to pick.
# Sets TUI_VALUE (and TUI_SELECTED index).
tui_select() {
    local prompt="$1"; shift
    local opts=("$@") n=${#opts[@]} idx=0 key key2 i
    printf '%s\n' "$prompt"
    while true; do
        for i in "${!opts[@]}"; do
            if [ "$i" -eq "$idx" ]; then
                printf '  \033[1;36m> %s\033[0m\n' "${opts[$i]}"
            else
                printf '    %s\n' "${opts[$i]}"
            fi
        done
        printf '  \033[2m(a/d or arrows to move, Enter to select)\033[0m '
        IFS= read -rsn1 key || key=""
        printf '\r\033[K'
        printf '\033[%dA' "$n"
        case "$key" in
            a|A) idx=$(( (idx - 1 + n) % n )) ;;
            d|D) idx=$(( (idx + 1) % n )) ;;
            $'\x1b')
                IFS= read -rsn2 -t 0.05 key2 || key2=""
                case "$key2" in
                    '[D'|'[A') idx=$(( (idx - 1 + n) % n )) ;;
                    '[C'|'[B') idx=$(( (idx + 1) % n )) ;;
                esac ;;
        esac
        if [ -z "$key" ]; then
            TUI_SELECTED="$idx"
            TUI_VALUE="${opts[$idx]}"
            return 0
        fi
    done
}

detect_os() {
    case "$(uname -s)" in
        Linux)
            if grep -qi microsoft /proc/version 2>/dev/null; then echo wsl; else echo linux; fi ;;
        Darwin) echo macos ;;
        *) echo unknown ;;
    esac
}
OS="$(detect_os)"

HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
    aarch64|arm64) GUEST_ARCH="aarch64" ;;
    x86_64|amd64)  GUEST_ARCH="x86_64"  ;;
    armv7l|armhf)  GUEST_ARCH="arm" ;;
    i686|i386)     GUEST_ARCH="i386" ;;
    riscv64)       GUEST_ARCH="riscv64" ;;
    ppc64le|ppc64) GUEST_ARCH="ppc64le" ;;
    s390x)         GUEST_ARCH="s390x" ;;
    loongarch64)   GUEST_ARCH="loongarch64" ;;
    *)             GUEST_ARCH="$HOST_ARCH" ;;
esac

load_conf() {
    CONTAINER="$DEFAULT_CONTAINER"; MOUNTPOINT="$HOME/vault"
    SIZE="$DEFAULT_SIZE"; UNSUPPORTED="off"; ENCRYPT="yes"
    if [ -f "$CONF" ]; then
        # shellcheck disable=SC1090
        . "$CONF"
    fi
}

save_conf() {
    mkdir -p "$STATE_DIR"
    {
        echo "CONTAINER=\"$CONTAINER\""
        echo "MOUNTPOINT=\"$MOUNTPOINT\""
        echo "SIZE=\"$SIZE\""
        echo "UNSUPPORTED=\"$UNSUPPORTED\""
        echo "ENCRYPT=\"$ENCRYPT\""
    } > "$CONF"
}

vault_mounted() { mountpoint -q "$MOUNTPOINT" 2>/dev/null || [ -d "$MOUNTPOINT" ] && ls "$MOUNTPOINT" >/dev/null 2>&1 && [ -n "$(ls -A "$MOUNTPOINT" 2>/dev/null)" ]; }

on_linux() { [ "$OS" = linux ] || [ "$OS" = wsl ]; }

# --------------------------------------------------------- dependencies
# UEFI firmware locations, in the order the generated launcher checks them.
fw_candidates() {
    case "${1:-$GUEST_ARCH}" in
        aarch64|arm)
            printf '%s\n' \
                /usr/share/AAVMF/AAVMF_CODE.fd \
                /usr/share/qemu-efi-aarch64/QEMU_EFI.fd \
                /usr/share/edk2/aarch64/QEMU_CODE.fd \
                /usr/share/edk2/aarch64/QEMU_EFI.fd \
                /opt/homebrew/share/qemu/edk2-aarch64-code.fd \
                /usr/local/share/qemu/edk2-aarch64-code.fd ;;
        x86_64|i386)
            printf '%s\n' \
                /usr/share/OVMF/OVMF_CODE.fd \
                /usr/share/OVMF/OVMF_CODE_4M.fd \
                /usr/share/edk2/x64/OVMF_CODE.fd \
                /usr/share/edk2/ovmf/OVMF_CODE.fd \
                /opt/homebrew/share/qemu/edk2-x86_64-code.fd \
                /usr/local/share/qemu/edk2-x86_64-code.fd ;;
    esac
}
needs_firmware() {
    case "$GUEST_ARCH" in
        aarch64|arm|x86_64|i386) return 0 ;;
        *) return 1 ;;
    esac
}
firmware_found() {
    local f
    while IFS= read -r f; do
        [ -f "$f" ] && return 0
    done < <(fw_candidates)
    return 1
}
iso_tool() {
    command -v genisoimage >/dev/null 2>&1 || command -v mkisofs >/dev/null 2>&1 \
        || command -v xorriso >/dev/null 2>&1
}
# On a graphical Linux desktop the .mp4 handler prompts with zenity/kdialog/yad.
need_gui_askpass() {
    [ "$OS" = linux ] || return 1
    { [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ]; } || return 1
    if command -v zenity >/dev/null 2>&1 || command -v kdialog >/dev/null 2>&1 \
       || command -v yad >/dev/null 2>&1; then
        return 1
    fi
    return 0
}
missing_linux_cmds() {
    local c out=""
    for c in cryptsetup qemu-img curl mkfs.ext4 python3 unzip "qemu-system-$GUEST_ARCH"; do
        command -v "$c" >/dev/null 2>&1 || out="$out $c"
    done
    iso_tool || out="$out genisoimage"
    echo "${out# }"
}
pkg_manager() {
    local pm
    for pm in apt-get dnf yum pacman zypper; do
        if command -v "$pm" >/dev/null 2>&1; then echo "$pm"; return 0; fi
    done
    return 0
}
# Package names for each supported package manager (installed when missing).
linux_package_list() {
    local pm="$1" pkgs=""
    case "$pm" in
        apt-get)
            pkgs="cryptsetup-bin qemu-utils curl e2fsprogs python3 unzip genisoimage"
            case "$GUEST_ARCH" in
                aarch64|arm)  pkgs="$pkgs qemu-system-arm qemu-system-gui qemu-efi-aarch64" ;;
                x86_64|i386)  pkgs="$pkgs qemu-system-x86 qemu-system-gui ovmf" ;;
                riscv64|ppc64le|ppc64|s390x|loongarch64)
                              pkgs="$pkgs qemu-system-misc qemu-system-gui" ;;
            esac ;;
        dnf|yum)
            pkgs="cryptsetup qemu-img curl e2fsprogs python3 unzip genisoimage"
            case "$GUEST_ARCH" in
                aarch64)      pkgs="$pkgs qemu-system-aarch64 edk2-aarch64" ;;
                arm)          pkgs="$pkgs qemu-system-arm edk2-arm" ;;
                x86_64|i386)  pkgs="$pkgs qemu-system-x86 edk2-ovmf" ;;
                riscv64|ppc64le|ppc64|s390x|loongarch64)
                              pkgs="$pkgs qemu-system-misc" ;;
            esac ;;
        pacman)
            # qemu-base carries the native-architecture system emulator and
            # its GTK/display/usb modules on Arch.
            pkgs="cryptsetup qemu-base curl e2fsprogs python unzip cdrtools"
            case "$GUEST_ARCH" in
                aarch64|arm) pkgs="$pkgs edk2-armvirt" ;;
                x86_64|i386) pkgs="$pkgs edk2-ovmf" ;;
            esac ;;
        zypper)
            pkgs="cryptsetup qemu-tools curl e2fsprogs python3 unzip genisoimage"
            case "$GUEST_ARCH" in
                aarch64|arm)  pkgs="$pkgs qemu-arm qemu-uefi-aarch64" ;;
                x86_64|i386)  pkgs="$pkgs qemu-x86 qemu-ovmf-x86_64" ;;
                ppc64le|ppc64) pkgs="$pkgs qemu-ppc" ;;
                s390x)        pkgs="$pkgs qemu-s390x" ;;
                riscv64|loongarch64) pkgs="$pkgs qemu-extra" ;;
            esac ;;
    esac
    if need_gui_askpass; then pkgs="$pkgs zenity"; fi
    echo "$pkgs"
}
as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        die "sudo is required to install missing dependencies. Install sudo or run as root."
    fi
}
install_linux_packages() {
    local pm pkgs
    pm="$(pkg_manager)"
    case "$pm" in
        apt-get|dnf|yum|pacman|zypper) ;;
        *)
            die "Missing dependencies need to be installed, but no supported package manager (apt-get, dnf, yum, pacman, zypper) was found.
Install them with your system's package manager and run this script again." ;;
    esac
    pkgs="$(linux_package_list "$pm")"
    msg "Installing dependencies with $pm: $pkgs"
    msg "(sudo may ask for your login password)"
    case "$pm" in
        apt-get)
            as_root env DEBIAN_FRONTEND=noninteractive apt-get update -qq \
                || die "apt-get update failed - check your internet connection and try again."
            # shellcheck disable=SC2086
            as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pkgs \
                || die "apt-get install failed. Run manually: sudo apt-get install $pkgs" ;;
        dnf)
            # shellcheck disable=SC2086
            as_root dnf install -y $pkgs \
                || die "dnf install failed. Run manually: sudo dnf install $pkgs" ;;
        yum)
            # shellcheck disable=SC2086
            as_root yum install -y $pkgs \
                || die "yum install failed. Run manually: sudo yum install $pkgs" ;;
        pacman)
            # shellcheck disable=SC2086
            as_root pacman -Sy --needed --noconfirm $pkgs \
                || die "pacman install failed. Run manually: sudo pacman -S $pkgs" ;;
        zypper)
            # shellcheck disable=SC2086
            as_root zypper --non-interactive --auto-agree-with-licenses install $pkgs \
                || die "zypper install failed. Run manually: sudo zypper install $pkgs" ;;
    esac
}
find_brew() {
    if command -v brew >/dev/null 2>&1; then
        command -v brew
        return 0
    fi
    local b
    for b in /opt/homebrew/bin/brew /usr/local/bin/brew; do
        if [ -x "$b" ]; then echo "$b"; return 0; fi
    done
    return 1
}
check_deps_macos() {
    command -v hdiutil >/dev/null 2>&1 || die "hdiutil missing (should ship with macOS)."
    if command -v "qemu-system-$GUEST_ARCH" >/dev/null 2>&1; then
        msg "Dependencies OK"
        return 0
    fi
    warn "Missing dependencies: qemu-system-$GUEST_ARCH"
    local brew
    brew="$(find_brew || true)"
    if [ -z "$brew" ]; then
        msg "Homebrew not found - installing Homebrew (may ask for your password)"
        NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" \
            || die "Homebrew installation failed. Install it from https://brew.sh and run this script again."
        brew="$(find_brew || true)"
        [ -n "$brew" ] || die "Homebrew was installed but brew was not found. Add it to PATH and try again."
    fi
    if ! command -v brew >/dev/null 2>&1; then
        eval "$("$brew" shellenv)" || true
    fi
    msg "Installing dependencies with Homebrew: qemu"
    brew install qemu || die "brew install qemu failed - check your internet connection and try again."
    command -v "qemu-system-$GUEST_ARCH" >/dev/null 2>&1 \
        || die "qemu-system-$GUEST_ARCH is still missing after 'brew install qemu'."
    msg "Dependencies installed"
}
# Check the platform requirements; install anything missing automatically.
check_deps() {
    if on_linux; then
        if [ "$(id -u)" -ne 0 ] && ! command -v sudo >/dev/null 2>&1; then
            die "sudo is required (to install dependencies, unlock and mount the vault). Install sudo or run as root."
        fi
        local missing desc
        missing="$(missing_linux_cmds)"
        desc="$missing"
        if needs_firmware && ! firmware_found; then
            desc="${desc:+$desc, }UEFI firmware"
        fi
        if need_gui_askpass; then
            desc="${desc:+$desc, }zenity (graphical password dialog)"
        fi
        if [ -n "$desc" ]; then
            warn "Missing dependencies: $desc"
            install_linux_packages
            missing="$(missing_linux_cmds)"
            desc="$missing"
            if needs_firmware && ! firmware_found; then
                desc="${desc:+$desc, }UEFI firmware"
            fi
            if [ -n "$desc" ]; then
                die "Dependencies are still missing after installation: $desc
Install them manually with your package manager and run this script again."
            fi
            if need_gui_askpass; then
                warn "No graphical password dialog (zenity/kdialog/yad) - the .mp4 handler falls back to a terminal."
            fi
            msg "Dependencies installed"
        else
            msg "Dependencies OK"
        fi
    elif [ "$OS" = macos ]; then
        check_deps_macos
    else
        die "Unsupported platform: $(uname -s). On Windows, run this script inside WSL2 (wsl --install Ubuntu)."
    fi
}

# ------------------------------------------------------- container handling
random_passphrase() {
    # 20 random alphanumerics, no SIGPIPE issues under pipefail
    od -An -N20 -tx1 /dev/urandom | tr -d ' \n' | cut -c1-20
}

read_passphrase() {
    local p1 p2
    printf 'Choose a passphrase (or type rpp for a random one): ' >&2; read -rs p1; echo >&2
    if [ "$p1" = rpp ]; then
        p1=$(random_passphrase)
        printf '\n\033[1;33mYour random passphrase is:\033[0m\n\n    \033[1m%s\033[0m\n\n' "$p1" >&2
        printf 'Write it down NOW - there is no recovery. Press Enter to use it: ' >&2
        read -r _
        printf '%s' "$p1"; return
    fi
    printf 'Repeat it: ' >&2; read -rs p2; echo >&2
    [ "$p1" = "$p2" ] || die "Passphrases did not match."
    [ -n "$p1" ] || die "Empty passphrase is not allowed."
    printf '%s' "$p1"
}

container_create() {
    [ -e "$CONTAINER" ] && die "$CONTAINER already exists - refusing to overwrite."
    msg "Creating sparse container $CONTAINER ($SIZE)"
    truncate -s "$SIZE" "$CONTAINER"
    if [ "$ENCRYPT" != yes ]; then
        msg "Unencrypted mode: writing a plain ext4 filesystem into the .mp4"
        mkfs.ext4 -q -F "$CONTAINER"
        return
    fi
    if on_linux; then
        printf '%s' "$PASSPHRASE" | cryptsetup luksFormat --batch-mode --key-file - "$CONTAINER"
    elif [ "$OS" = macos ]; then
        hdiutil create -type SPARSE -fs APFS -volname vault \
            -encryption AES-256 -stdinpass -size "$SIZE" "$CONTAINER" >/dev/null
        [ -e "$CONTAINER.sparseimage" ] && mv "$CONTAINER.sparseimage" "$CONTAINER"
    fi
}

container_open() {
    mkdir -p "$MOUNTPOINT"
    if on_linux; then
        if [ "$ENCRYPT" = yes ]; then
            printf '%s' "$PASSPHRASE" | cryptsetup open --key-file - "$CONTAINER" vault
            TARGET=/dev/mapper/vault
        else
            TARGET="$CONTAINER"
        fi
        if ! blkid "$TARGET" | grep -q ext4; then
            mkfs.ext4 -q "$TARGET"
        fi
        if [ "$ENCRYPT" = yes ]; then
            sudo mount "$TARGET" "$MOUNTPOINT"
        else
            sudo mount -o loop "$TARGET" "$MOUNTPOINT"
        fi
        sudo chown "$USER:$USER" "$MOUNTPOINT" 2>/dev/null || true
    elif [ "$OS" = macos ]; then
        if [ "$ENCRYPT" = yes ]; then
            printf '%s' "$PASSPHRASE" | hdiutil attach -stdinpass -mountpoint "$MOUNTPOINT" "$CONTAINER" >/dev/null
        else
            hdiutil attach -mountpoint "$MOUNTPOINT" "$CONTAINER" >/dev/null
        fi
    fi
}

container_close() {
    if on_linux; then
        mountpoint -q "$MOUNTPOINT" && sudo umount "$MOUNTPOINT"
        [ "$ENCRYPT" = yes ] && [ -e /dev/mapper/vault ] && sudo cryptsetup close vault
    elif [ "$OS" = macos ]; then
        hdiutil detach "$MOUNTPOINT" >/dev/null 2>&1 || true
    fi
}

ask_passphrase_for_open() {
    local p
    printf 'Container passphrase: ' >&2; read -rs p; echo >&2
    PASSPHRASE="$p"
}

# ------------------------------------------------------------ launcher file
write_launcher() {
    local f="$MOUNTPOINT/launch-vm.sh"
    cat > "$f" <<'LAUNCH'
#!/usr/bin/env bash
# Boot menu + launcher for the hidden VMs. Generated by hidden-vm.
# hidden-vm launcher format 2 (OpenGL/X11 display)
# Usage: ./launch-vm.sh [os-name]
set -eo pipefail
VMDIR="$(cd "$(dirname "$0")" && pwd)"
CONF="$VMDIR/vms.conf"
RAM="${RAM:-2560M}"
CPUS="${CPUS:-3}"

HOST_ARCH="$(uname -m)"
case "$HOST_ARCH" in
    aarch64|arm64) GUEST_ARCH="aarch64" ;;
    x86_64|amd64)  GUEST_ARCH="x86_64" ;;
    armv7l|armhf)   GUEST_ARCH="arm" ;;
    i686|i386)      GUEST_ARCH="i386" ;;
    riscv64)        GUEST_ARCH="riscv64" ;;
    ppc64le|ppc64)  GUEST_ARCH="ppc64le" ;;
    s390x)          GUEST_ARCH="s390x" ;;
    loongarch64)    GUEST_ARCH="loongarch64" ;;
    *)              GUEST_ARCH="$HOST_ARCH" ;;
esac
QEMU="qemu-system-$GUEST_ARCH"
# 32-bit x86 guests can run on the x86_64 binary if the i386 one is absent
if ! command -v "$QEMU" >/dev/null && [ "$GUEST_ARCH" = i386 ] && command -v qemu-system-x86_64 >/dev/null; then
    QEMU=qemu-system-x86_64
fi
command -v "$QEMU" >/dev/null || { echo "Missing $QEMU - install QEMU first."; exit 1; }
HAS_PCI=1
[ "$GUEST_ARCH" = s390x ] && HAS_PCI=0

# ---- OS list (name|disk|iso per line) ----
names=(); disks=(); isos=()
if [ -f "$CONF" ]; then
    while IFS='|' read -r n d i; do
        case "$n" in ''|\#*) continue ;; esac
        names+=("$n"); disks+=("$d"); isos+=("$i")
    done < "$CONF"
fi
[ ${#names[@]} -gt 0 ] || { echo "No OS entries in $CONF - run the installer/update."; exit 1; }

# ---- pick which OS to boot ----
idx=""
if [ $# -ge 1 ]; then
    for i in "${!names[@]}"; do
        [ "${names[$i]}" = "$1" ] && idx="$i"
    done
    [ -n "$idx" ] || { echo "Unknown OS '$1'. Entries: ${names[*]}"; exit 1; }
elif [ -t 0 ] && [ -t 1 ]; then
    echo
    echo "  Which OS do you want to boot?"
    for i in "${!names[@]}"; do
        printf '  %d) %s\n' "$((i+1))" "${names[$i]}"
    done
    printf 'Boot [1]: '; read -r c
    idx=$(( ${c:-1} - 1 ))
    [ "$idx" -ge 0 ] && [ "$idx" -lt "${#names[@]}" ] || { echo "Invalid choice"; exit 1; }
else
    idx=0   # non-interactive (e.g. autoboot): first entry
fi
NAME="${names[$idx]}"
DISK="$VMDIR/${disks[$idx]}"
ISO=""
iso_val="${isos[$idx]:-}"
if [ -n "$iso_val" ]; then
    case "$iso_val" in
        /*) [ -f "$iso_val" ] && ISO="$iso_val" ;;          # any ISO on the system
        *)  [ -f "$VMDIR/$iso_val" ] && ISO="$VMDIR/$iso_val" ;;
    esac
fi
echo "Booting: $NAME"

# ---- UEFI firmware (only aarch64 and x86_64 use it; others boot qemu's built-ins) ----
FW=""
if [ "$GUEST_ARCH" = aarch64 ] || [ "$GUEST_ARCH" = arm ]; then
    for f in /usr/share/AAVMF/AAVMF_CODE.fd /usr/share/qemu-efi-aarch64/QEMU_EFI.fd \
             /usr/share/edk2/aarch64/QEMU_CODE.fd /usr/share/edk2/aarch64/QEMU_EFI.fd \
             /opt/homebrew/share/qemu/edk2-aarch64-code.fd /usr/local/share/qemu/edk2-aarch64-code.fd; do
        [ -f "$f" ] && FW="$f" && break
    done
elif [ "$GUEST_ARCH" = x86_64 ] || [ "$GUEST_ARCH" = i386 ]; then
    for f in /usr/share/OVMF/OVMF_CODE.fd /usr/share/OVMF/OVMF_CODE_4M.fd \
             /usr/share/edk2/x64/OVMF_CODE.fd /usr/share/edk2/ovmf/OVMF_CODE.fd \
             /opt/homebrew/share/qemu/edk2-x86_64-code.fd /usr/local/share/qemu/edk2-x86_64-code.fd; do
        [ -f "$f" ] && FW="$f" && break
    done
fi
if [ "$GUEST_ARCH" = aarch64 ] && [ -z "$FW" ]; then
    echo "UEFI firmware not found (install qemu-efi-aarch64)."; exit 1
fi

# UEFI variables: volatile by default so savevm snapshots work (a writable
# pflash varstore cannot be snapshotted / resumed cleanly). The firmware
# still finds Windows on the disk by itself. NOVARS=0 keeps NVRAM persistent
# in uefi_vars.fd between boots instead.
VARS_OPTS=()
if [ -n "$FW" ]; then
    VARS_OPTS=(-drive "if=pflash,format=raw,readonly=on,file=$FW")
    if [ "${NOVARS:-1}" = 0 ]; then
        VARS="$VMDIR/uefi_vars.fd"
        [ -f "$VARS" ] || dd if=/dev/zero of="$VARS" bs=1M count=64 status=none
        VARS_OPTS+=(-drive "if=pflash,format=raw,file=$VARS")
    fi
fi

MACHINE=(); ACCEL=(); DISPLAY_OPT=()
case "$GUEST_ARCH" in
    aarch64) MACHINE=(-M virt,highmem=off) ;;
    arm)     MACHINE=(-M virt) ;;
    riscv64) MACHINE=(-M virt) ;;
    ppc64le) MACHINE=(-M pseries) ;;
    s390x)   MACHINE=(-M s390-ccw-virtio) ;;
esac
if [ "$(uname -s)" = Darwin ]; then
    ACCEL=(-accel hvf -cpu host); DISPLAY_OPT=(-display cocoa)
else
    if [ -r /dev/kvm ]; then ACCEL=(-accel kvm -cpu host); else ACCEL=(-cpu max); fi
    if [ "$HAS_PCI" = 1 ]; then
        # Windowed by default; show-menubar=off keeps the guest as large as
        # possible (in fullscreen the menu bar would eat 30px of the screen).
        # Ctrl+Alt+F still toggles QEMU fullscreen.
        #
        # Smooth display: on Linux with an X server (X11 or XWayland) render
        # through OpenGL. It is much smoother than the plain 2D blit, but
        # GDK's native-Wayland GL path is broken on some compositors (labwc:
        # "GtkGLArea ... lacks DMABUF support"), so use GDK's X11 backend
        # there. GL=0 forces the plain display; QEMU_DISPLAY=sdl picks SDL.
        DISPLAY_NAME="${QEMU_DISPLAY:-gtk}"
        DISPLAY_OPTS="zoom-to-fit=on,show-menubar=off"
        if [ "$(uname -s)" = Linux ] && [ "$DISPLAY_NAME" = gtk ] && [ "${GL:-1}" != 0 ]; then
            xd="${DISPLAY:-}"; xd="${xd##*:}"; xd="${xd%%.*}"
            if [ -n "${DISPLAY:-}" ] && [ -n "$xd" ] \
               && [ -e "${HIDDEN_VM_X11_SOCK_DIR:-/tmp/.X11-unix}/X$xd" ]; then
                export GDK_BACKEND=x11
                DISPLAY_OPTS="gl=on,$DISPLAY_OPTS"
            fi
        fi
        DISPLAY_OPT=(-display "$DISPLAY_NAME,$DISPLAY_OPTS")
    else
        DISPLAY_OPT=(-display none)
    fi
fi

[ -f "$DISK" ] || qemu-img create -f qcow2 "$DISK" 30G

# Windowed by default so the VM can be minimized and used alongside other
# apps. FULLSCREEN=1 starts it fullscreen instead (and installs the labwc
# fullscreen rule on desktops that need it).
FULLSCREEN="${FULLSCREEN:-0}"
FS_OPT=()
[ "$FULLSCREEN" = 1 ] && FS_OPT=(-full-screen)

# Under labwc (Wayland on Raspberry Pi OS, Lubuntu, ...) QEMU's -full-screen
# is ignored, so a window rule is needed to fullscreen QEMU on sight. In
# windowed mode (the default) remove that rule again if an earlier version
# installed it, otherwise labwc would force the "windowed" VM fullscreen.
# Idempotent: only edits the file when something actually changes, then
# reloads labwc.
ensure_labwc() {
    [ "${HIDDEN_VM_LABWC:-1}" = 1 ] || return 0
    if ! pgrep -x labwc >/dev/null 2>&1 && [ "${HIDDEN_VM_LABWC_FORCE:-0}" != 1 ]; then return 0; fi
    local rc="${XDG_CONFIG_HOME:-$HOME/.config}/labwc/rc.xml"
    local mode=add
    [ "$FULLSCREEN" = 1 ] || mode=remove
    mkdir -p "$(dirname "$rc")"
    if python3 - "$rc" "$mode" <<'PY'
import os, shutil, sys, xml.etree.ElementTree as ET
path, mode = sys.argv[1], sys.argv[2]
if mode == "remove" and not os.path.exists(path):
    sys.exit(3)
if os.path.exists(path):
    try:
        root = ET.parse(path).getroot()
    except Exception:
        if mode == "remove":
            sys.exit(3)
        shutil.copy2(path, path + ".bak")
        root = ET.Element("labwc_config")
else:
    root = ET.Element("labwc_config")
if root.tag != "labwc_config":
    sys.exit(0)
def is_qemu_fullscreen(r):
    return r.get("title") == "QEMU" and any(a.get("name") == "ToggleFullscreen" for a in r.findall("action"))
def fullscreens_qemu(root):
    rules = root.find("windowRules")
    if rules is None:
        return False
    return any(is_qemu_fullscreen(r) for r in rules.findall("windowRule"))
changed = False
rules = root.find("windowRules")
if mode == "remove":
    if rules is None:
        sys.exit(3)
    for r in list(rules.findall("windowRule")):
        if is_qemu_fullscreen(r):
            rules.remove(r)
            changed = True
    if len(list(rules)) == 0:
        root.remove(rules)
    if not changed:
        sys.exit(3)
else:
    if fullscreens_qemu(root):
        sys.exit(3)
    if rules is None:
        rules = ET.SubElement(root, "windowRules")
    r = ET.SubElement(rules, "windowRule", {"title": "QEMU", "matchOnce": "true"})
    ET.SubElement(r, "action", {"name": "ToggleFullscreen"})
try:
    ET.indent(root, space="  ")
except AttributeError:
    pass
if os.path.exists(path):
    shutil.copy2(path, path + ".bak")
tmp = path + ".tmp"
with open(tmp, "w") as f:
    f.write('<?xml version="1.0"?>\n')
    f.write(ET.tostring(root, encoding="unicode"))
    f.write("\n")
os.replace(tmp, path)
PY
    then
        if [ "${HIDDEN_VM_RELOAD:-1}" = 1 ]; then pkill -HUP -x labwc 2>/dev/null || true; fi
    fi
}
# (called just before QEMU starts, so the compositor reloads before the window maps)

# Instant boot: resume from a snapshot if one exists (see vmctl.sh).
# Create it once with:  ./vmctl.sh save     (while the VM is running and idle)
# Disable resume for one launch with:  RESUME=0 ./launch-vm.sh
LOADVM=()
SNAP="${SNAP_NAME:-quickboot}"
if [ "${RESUME:-1}" = 1 ] && qemu-img snapshot -l "$DISK" 2>/dev/null | grep -qw "$SNAP"; then
    LOADVM=(-loadvm "$SNAP")
    echo "Resuming from snapshot '$SNAP' (set RESUME=0 to cold boot)"
fi

AIO_OPT=""
[ "$(uname -s)" = Linux ] && AIO_OPT=",aio=io_uring"

ISO_OPTS=()
n=0
add_iso() {  # bootindex starts at 1: the OS disk (bootindex 0) is always tried first
    ISO_OPTS+=(-drive "file=$1,media=cdrom,if=none,id=cd$n")
    ISO_OPTS+=(-device "usb-storage,drive=cd$n,bootindex=$((n+1))")
    n=$((n+1))
}
[ -n "$ISO" ] && add_iso "$ISO"
[ -f "$VMDIR/virtio-win.iso" ] && add_iso "$VMDIR/virtio-win.iso"

# Tools CD (autounattend.xml, optimize-windows.ps1, ...): attached only
# while it is useful - during a first-time install (automatic on a brand-new
# empty disk, or INSTALL=1) or on demand with TOOLS=1. On a normal boot it
# is left out: UEFI would probe it before Windows and snapshots would then
# depend on it being attached every time.
CD_OPT=()
TOOLS_CD="$VMDIR/../windows-tools.iso"
[ -f "$TOOLS_CD" ] || TOOLS_CD="$VMDIR/windows-tools.iso"
INSTALL_MODE="${INSTALL:-}"
if [ -z "$INSTALL_MODE" ] && [ -f "$TOOLS_CD" ] && [ -f "$DISK" ] \
   && ! qemu-img map --output=json "$DISK" 2>/dev/null | grep -q '"present": true'; then
    INSTALL_MODE=1
fi
if [ -f "$TOOLS_CD" ] && { [ "$INSTALL_MODE" = 1 ] || [ "${TOOLS:-0}" = 1 ]; }; then
    CD_OPT+=(
        -drive "file=$TOOLS_CD,media=cdrom,if=none,id=tools"
        -device "usb-storage,drive=tools,bootindex=9"
    )
    : > "$VMDIR/.tools-attached"
    echo "Tools CD attached ($TOOLS_CD)"
else
    rm -f "$VMDIR/.tools-attached"
fi

# Match the GPU's preferred resolution to the host screen so the guest can
# run 1:1 with no black bars. Override with XRES=1600 YRES=900.
XR="${XRES:-}"; YR="${YRES:-}"
if [ -z "$XR" ] || [ -z "$YR" ]; then
    dims=""
    if command -v xrandr >/dev/null 2>&1; then
        # try the inherited DISPLAY first, then :0 (systemd/autoboot has none)
        for d in "${DISPLAY:-}" ":0"; do
            [ -n "$d" ] || continue
            dims=$(DISPLAY="$d" xrandr 2>/dev/null | awk '/ connected/ { for (i = 1; i <= NF; i++) if ($i ~ /^[0-9]+x[0-9]+[+]/) { split($i, a, "+"); print a[1]; exit } }')
            [ -n "$dims" ] && break
        done
    fi
    if [ -z "$dims" ] && command -v wlr-randr >/dev/null 2>&1; then
        rt="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
        for wd in "${WAYLAND_DISPLAY:-}" "wayland-0" "wayland-1"; do
            [ -n "$wd" ] || continue
            dims=$(XDG_RUNTIME_DIR="$rt" WAYLAND_DISPLAY="$wd" wlr-randr 2>/dev/null | awk '/current/ { print $1; exit }')
            [ -n "$dims" ] && break
        done
    fi
    case "$dims" in
        [0-9]*x[0-9]*) XR="${dims%x*}"; YR="${dims#*x}" ;;
    esac
fi
GPU_DEV="virtio-gpu-pci"
if [ -n "$XR" ] && [ -n "$YR" ]; then GPU_DEV="virtio-gpu-pci,xres=$XR,yres=$YR"; fi

DEV_OPTS=(-nic "user,model=virtio-net-pci")
if [ "$HAS_PCI" = 1 ]; then
    DEV_OPTS+=(-device qemu-xhci -device usb-kbd -device usb-tablet -device "$GPU_DEV")
fi

# OS disk first in the firmware boot order (bootindex=0): UEFI boots the OS
# directly instead of trying (and failing on) attached CD-ROMs first.
DISK_OPTS=()
if [ "$HAS_PCI" = 1 ]; then
    DISK_OPTS=(-drive "file=$DISK,if=none,id=hd0,cache=writeback,discard=unmap$AIO_OPT"
               -device "virtio-blk-pci,drive=hd0,bootindex=0")
else
    DISK_OPTS=(-drive "file=$DISK,if=virtio,cache=writeback,discard=unmap$AIO_OPT")
fi

ensure_labwc
rm -f "$VMDIR/mon.sock"
exec "$QEMU" "${MACHINE[@]}" "${ACCEL[@]}" -smp "$CPUS" -m "$RAM" \
    "${VARS_OPTS[@]}" \
    "${DISK_OPTS[@]}" \
    "${DEV_OPTS[@]}" \
    "${ISO_OPTS[@]}" \
    ${CD_OPT[@]+"${CD_OPT[@]}"} \
    -monitor "unix:$VMDIR/mon.sock,server,nowait" \
    -serial "file:$VMDIR/serial.log" \
    ${FS_OPT[@]+"${FS_OPT[@]}"} \
    ${LOADVM[@]+"${LOADVM[@]}"} \
    "${DISPLAY_OPT[@]}"
LAUNCH
    chmod +x "$f"
    # companion: talk to the running VM's monitor (snapshot control)
    cat > "$MOUNTPOINT/vmctl.sh" <<'VMCTL'
#!/usr/bin/env bash
# Control the running hidden VM through its monitor socket.
#   ./vmctl.sh list          show snapshots
#   ./vmctl.sh save [name]   freeze the running VM into a snapshot (default: quickboot)
#   ./vmctl.sh del  [name]   delete a snapshot
# After "save", every launch resumes in seconds instead of booting Windows.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SOCK="${MON_SOCK:-$HERE/windows/mon.sock}"
[ -S "$SOCK" ] || SOCK="$HERE/mon.sock"
[ -S "$SOCK" ] || { echo "VM is not running (no monitor socket at $SOCK)."; exit 1; }
cmd="${1:-list}"; name="${2:-quickboot}"
case "$cmd" in
    save) hmp="savevm $name" ;;
    del)  hmp="delvm $name" ;;
    list) hmp="info snapshots" ;;
    *) echo "usage: $0 save|del|list [name]"; exit 1 ;;
esac
if [ "$cmd" = save ]; then
    for m in "$HERE/.tools-attached" "$HERE/windows/.tools-attached"; do
        if [ -f "$m" ]; then
            echo "Refusing to save a snapshot while the helper CD is attached (TOOLS=1/INSTALL=1 run)."
            echo "Restart normally (no TOOLS/INSTALL), then run '$0 save' again."
            exit 1
        fi
    done
fi
exec python3 - "$SOCK" "$hmp" <<'PY'
import socket, sys, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1])
s.settimeout(2)
try: s.recv(65536)
except OSError: pass
s.sendall((sys.argv[2] + "\n").encode())
time.sleep(3)
out = b""
try:
    while True:
        chunk = s.recv(65536)
        if not chunk: break
        out += chunk
except OSError: pass
print(out.decode(errors="replace"))
PY
VMCTL
    chmod +x "$MOUNTPOINT/vmctl.sh"
    # keep the old name working (e.g. for autoboot watchers)
    if [ -f "$MOUNTPOINT/launch-windows.sh" ]; then
        cat > "$MOUNTPOINT/launch-windows.sh" <<'WRAP'
#!/usr/bin/env bash
exec "$(cd "$(dirname "$0")" && pwd)/launch-vm.sh" "$@"
WRAP
        chmod +x "$MOUNTPOINT/launch-windows.sh"
    fi
    msg "Wrote $f"
}

# --------------------------------------------------- multi-OS registry file
vms_conf_init() {
    local f="$MOUNTPOINT/vms.conf" iso
    [ -f "$f" ] && return 0
    if [ -f "$MOUNTPOINT/disk.qcow2" ]; then
        iso=$(ls "$MOUNTPOINT"/*.iso 2>/dev/null | grep -vi virtio-win | head -n1 || true)
        printf 'windows|disk.qcow2|%s\n' "$(basename "${iso:-}")" > "$f"
        msg "Migrated existing disk.qcow2 into vms.conf"
    else
        : > "$f"
    fi
}

add_os_entry() {
    local count name disk
    count=$(grep -cv '^\s*$' "$MOUNTPOINT/vms.conf" 2>/dev/null || echo 0)
    printf 'Name for this OS [os%d]: ' "$((count + 1))"; read -r name
    name="${name:-os$((count + 1))}"
    disk="disk-$name.qcow2"
    [ -f "$MOUNTPOINT/$disk" ] || qemu-img create -f qcow2 "$MOUNTPOINT/$disk" 30G >/dev/null
    choose_os
    printf '%s|%s|%s\n' "$name" "$disk" "${CHOSEN_ISO:-}" >> "$MOUNTPOINT/vms.conf"
    msg "Added '$name' (disk: $disk, iso: ${CHOSEN_ISO:-none})"
    case "${CHOSEN_ISO:-}" in
        *[Ww]in*) download_debloat ;;
    esac
}

# ------------------------------------------------ Windows driver installer
write_driver_script() {
    local f="$MOUNTPOINT/install-drivers.ps1"
    cat > "$f" <<'PWSH'
# Install ALL virtio drivers into this Windows guest.
# Run as Administrator while virtio-win.iso is attached as a CD drive.
$ErrorActionPreference = 'Continue'
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'ARM64' } else { 'amd64' }

$root = $null
foreach ($l in (Get-PSDrive -PSProvider FileSystem).Name) {
    if (Test-Path "${l}:\NetKVM\w11\$arch") { $root = "${l}:\"; break }
}
if (-not $root) { Write-Host "virtio-win.iso not found on any drive - attach it first."; exit 1 }

Write-Host "Driver ISO : $root"
Write-Host "Guest arch : $arch"
$infs = Get-ChildItem -Path $root -Recurse -Filter *.inf -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match "\\w11\\$arch\\" }
foreach ($inf in $infs) {
    Write-Host "==> $($inf.FullName)"
    pnputil /add-driver "$($inf.FullName)" /install
}
Write-Host ""
Write-Host "Finished. Reboot Windows to load all new drivers."
PWSH
    msg "Wrote $f"
}

write_bypass_helper() {
    local f="$MOUNTPOINT/bypass.cmd"
    if [ "$UNSUPPORTED" = on ]; then
        cp "$SCRIPT_DIR/extras/bypass.cmd" "$f"
        msg "Unsupported mode ON - bypass.cmd placed in the vault"
    else
        rm -f "$f"
    fi
}

download_extras() {
    local iso="$MOUNTPOINT/virtio-win.iso"
    if [ ! -f "$iso" ]; then
        msg "Downloading virtio drivers (needed by Windows guests)"
        curl -L --fail --retry 5 --retry-all-errors -o "$iso" "$VIRTIO_URL" \
            || warn "Driver download failed - you can fetch it later from $VIRTIO_URL"
    fi
}

# Build a tiny extra CD with autounattend.xml so Windows Setup applies the
# hardware-check bypass by itself (no Shift+F10/regedit needed).
make_windows_tools_iso() {
    local tpl="$SCRIPT_DIR/extras/autounattend.xml" out="$MOUNTPOINT/windows-tools.iso" arch work
    [ -f "$tpl" ] || { warn "autounattend template missing"; return 0; }
    local iso_bin=""
    if command -v genisoimage >/dev/null 2>&1; then iso_bin=genisoimage
    elif command -v mkisofs >/dev/null 2>&1; then iso_bin=mkisofs
    elif command -v xorriso >/dev/null 2>&1; then iso_bin=xorriso
    else
        warn "genisoimage/mkisofs/xorriso not installed - skipping the unattended bypass medium"
        return 0
    fi
    arch=arm64
    [ "$GUEST_ARCH" = x86_64 ] && arch=amd64
    work=$(mktemp -d)
    sed "s/__ARCH__/$arch/g" "$tpl" > "$work/autounattend.xml"
    # guest-side helpers that should be reachable from inside Windows
    for f in optimize-windows.ps1 optimize-windows.cmd install-drivers.ps1; do
        [ -f "$SCRIPT_DIR/extras/$f" ] && cp "$SCRIPT_DIR/extras/$f" "$work/"
    done
    if [ "$iso_bin" = xorriso ]; then
        xorriso -as mkisofs -quiet -o "$out" -J -R -V WINTOOLS "$work"
    else
        "$iso_bin" -quiet -o "$out" -J -R -V WINTOOLS "$work"
    fi
    rm -rf "$work"
    msg "Wrote $out (Windows Setup will apply the bypass automatically)"
}

download_debloat() {
    local zip="$MOUNTPOINT/Win11Debloat.zip"
    if [ ! -d "$MOUNTPOINT/Win11Debloat" ]; then
        msg "Downloading Win11Debloat (removes Windows bloatware)"
        if curl -L --fail --retry 5 --retry-all-errors -o "$zip" \
                "https://github.com/Raphire/Win11Debloat/archive/refs/heads/master.zip"; then
            if command -v unzip >/dev/null; then
                unzip -q -o "$zip" -d "$MOUNTPOINT" || warn "unzip failed"
                [ -d "$MOUNTPOINT/Win11Debloat-master" ] && mv "$MOUNTPOINT/Win11Debloat-master" "$MOUNTPOINT/Win11Debloat"
                rm -f "$zip"
            else
                warn "unzip not installed - left $zip in the vault, extract it yourself."
            fi
        else
            warn "Win11Debloat download failed - get it later from https://github.com/Raphire/Win11Debloat"
        fi
    fi
    cat > "$MOUNTPOINT/debloat-windows.cmd" <<'CMD'
@echo off
rem Run inside the Windows guest as Administrator to remove bloatware.
powershell -ExecutionPolicy Bypass -File "%~dp0Win11Debloat\Win11Debloat.ps1"
pause
CMD
}

# ------------------------------------------------------------ OS selection
latest_from_listing() {  # url grep-regex
    curl -sL "$1" | grep -oE "$2" | sort -V | tail -n1
}

resolve_iso_url() {  # distro arm-name x86-name
    local d="$1" suffix
    case "$GUEST_ARCH" in
        aarch64) suffix="$2" ;;
        x86_64)  suffix="$3" ;;
        *) die "No ISO list for $GUEST_ARCH - use option 4 and paste a URL or a local ISO path." ;;
    esac
    case "$d" in
        debian)
            local base="https://cdimage.debian.org/debian-cd/current/$suffix/iso-cd" f
            f=$(latest_from_listing "$base/" "debian-[0-9.]+-$suffix-netinst\\.iso")
            [ -n "$f" ] && echo "$base/$f" ;;
        ubuntu)
            local base="https://cdimage.ubuntu.com/ubuntu/releases/24.04/release" f
            f=$(latest_from_listing "$base/" "ubuntu-[0-9.]+-desktop-$suffix\\.iso")
            [ -z "$f" ] && f=$(latest_from_listing "$base/" "ubuntu-[0-9.]+-live-server-$suffix\\.iso")
            [ -n "$f" ] && echo "$base/$f" ;;
        fedora)
            local rel base f
            rel=$(curl -sL "https://download.fedoraproject.org/pub/fedora/linux/releases/" \
                  | grep -oE 'href="[0-9]+/"' | tr -dc '0-9\n' | sort -n | tail -1)
            base="https://download.fedoraproject.org/pub/fedora/linux/releases/$rel/Workstation/$suffix/iso"
            f=$(latest_from_listing "$base/" 'Fedora-Workstation-Live[^"]*\.iso')
            [ -n "$f" ] && echo "$base/$f" ;;
    esac
}

choose_os() {
    CHOSEN_ISO=""
    echo
    tui_select "Which OS do you want to install into the vault?" \
        "Windows 11" "Linux" "Skip (I'll add the ISO myself)"
    case "$TUI_VALUE" in
        Windows*)
            echo
            echo "Microsoft's download links are session-bound, so the Windows ISO"
            echo "cannot be fetched automatically. Download it in a browser from:"
            echo "  https://www.microsoft.com/software-download/windows11arm64"
            local found
            found=$(ls "$HOME"/Downloads/*Win11*[Aa]rm64*.iso 2>/dev/null | head -n1 || true)
            [ -z "$found" ] && found=$(ls "$HOME"/Downloads/Win11*.iso 2>/dev/null | head -n1 || true)
            if [ -n "$found" ] && [ -f "$found" ]; then
                printf 'Found %s - copy it into the vault now? [Y/n]: ' "$found"; read -r a
                case "$a" in
                    n|N) ;;
                    *) cp "$found" "$MOUNTPOINT/"; CHOSEN_ISO="$(basename "$found")"; msg "Copied $CHOSEN_ISO" ;;
                esac
            else
                warn "No Windows ISO found in ~/Downloads. Save it there, then re-run update."
            fi
            printf 'Automate the Windows 11 hardware-check bypass? [Y/n]: '; read -r a
            case "$a" in
                n|N) ;;
                *) make_windows_tools_iso ;;
            esac
            ;;
        2)
            echo
            tui_select "Which Linux distro?" \
                "Debian (netinst)" "Ubuntu (LTS desktop)" "Fedora (Workstation)" \
                "Other - URL or a local ISO file on this system"
            local url=""
            case "$TUI_VALUE" in
                Debian*) url=$(resolve_iso_url debian arm64 amd64) ;;
                Ubuntu*) url=$(resolve_iso_url ubuntu arm64 amd64) ;;
                Fedora*) url=$(resolve_iso_url fedora aarch64 x86_64) ;;
                Other*) printf 'ISO URL or path: '; read -r url ;;
            esac
            [ -n "$url" ] || die "Nothing given."
            if [ -f "$url" ]; then
                # local ISO - saved by path in vms.conf so it can be reused later
                case "$url" in
                    /*) ;;
                    *) url="$PWD/$url" ;;
                esac
                CHOSEN_ISO="$url"
                msg "Using local ISO $CHOSEN_ISO"
            else
                msg "Downloading $url"
                curl -L --fail --retry 5 --retry-all-errors \
                     -o "$MOUNTPOINT/$(basename "$url")" "$url" \
                     || die "Download failed - try again or download it manually."
                CHOSEN_ISO="$(basename "$url")"
            fi
            ;;
        *) msg "Skipped ISO selection." ;;
    esac
}

install_open_handler() {
    # Linux desktop integration: recognise the container by its LUKS header
    # (application/x-hidden-vm) and hand double-clicks to hidden-vm-open,
    # which unlocks/mounts the vault and starts the VM in a window.
    [ "$(uname -s)" = Linux ] || return 0
    local src="$SCRIPT_DIR/extras/hidden-vm-open" mime="$SCRIPT_DIR/extras/hidden-vm.xml"
    [ -f "$src" ] || return 0
    mkdir -p "$HOME/.local/bin" "$HOME/.local/share/applications" "$HOME/.local/share/mime/packages"
    install -m 755 "$src" "$HOME/.local/bin/hidden-vm-open"
    if [ -f "$mime" ]; then
        install -m 644 "$mime" "$HOME/.local/share/mime/packages/hidden-vm.xml"
        if command -v update-mime-database >/dev/null 2>&1; then
            update-mime-database "$HOME/.local/share/mime" >/dev/null 2>&1 || true
        fi
    fi
    local desktop="$HOME/.local/share/applications/hidden-vm-open.desktop"
    cat > "$desktop" <<EOF
[Desktop Entry]
Type=Application
Name=hidden-vm
Comment=Unlock and start the hidden VM inside an .mp4 container
Exec="$HOME/.local/bin/hidden-vm-open" %f
Icon=computer
Terminal=false
NoDisplay=true
Categories=System;Emulator;
MimeType=application/x-hidden-vm;
EOF
    chmod 644 "$desktop"
    if command -v update-desktop-database >/dev/null 2>&1; then
        update-desktop-database "$HOME/.local/share/applications" >/dev/null 2>&1 || true
    fi
    if command -v xdg-mime >/dev/null 2>&1; then
        xdg-mime default hidden-vm-open.desktop application/x-hidden-vm >/dev/null 2>&1 || true
    fi
    msg "Installed open-file handler (double-click ${CONTAINER:-$DEFAULT_CONTAINER} to start the VM)"
}

install_cryptsetup_wrapper() {
    # Linux CLI integration: /usr/local/bin/cryptsetup catches an interactive
    # open of the configured container as "vault" and starts the VM, so
    # `sudo cryptsetup open vault` is all that is needed. Everything else is
    # forwarded unchanged to the real cryptsetup.
    [ "$(uname -s)" = Linux ] || return 0
    local src="$SCRIPT_DIR/extras/cryptsetup-wrapper"
    local target="${HIDDEN_VM_CRYPT_WRAPPER_PATH:-/usr/local/bin/cryptsetup}"
    [ -f "$src" ] || return 0
    if [ -e "$target" ] && ! grep -q 'hidden-vm cryptsetup wrapper' "$target" 2>/dev/null; then
        warn "$target already exists and was not installed by hidden-vm - leaving it alone."
        return 0
    fi
    local ok=0
    if [ "$(id -u)" = 0 ]; then
        install -m 755 "$src" "$target" && ok=1
    elif command -v sudo >/dev/null 2>&1; then
        sudo install -m 755 "$src" "$target" && ok=1
    fi
    if [ "$ok" = 1 ]; then
        msg "Installed cryptsetup wrapper: 'sudo cryptsetup open vault' unlocks, mounts and starts the VM"
    else
        warn "Could not install $target - 'sudo cryptsetup open vault' will need the mount + launcher steps."
    fi
}

print_next_steps() {
    cat <<EOF

$(msg "Done!")
Container : $CONTAINER ($SIZE, sparse)
Mounted   : $MOUNTPOINT
Boot menu : $MOUNTPOINT/launch-vm.sh   (or launch-vm.sh <os-name>)
OS list   : $MOUNTPOINT/vms.conf       (name|disk|iso per line)

Next steps:
  1. Open the vault (either way unlocks, mounts and starts the VM):
       double-click $CONTAINER in your file manager
       sudo cryptsetup open vault
  2. In Windows guests, run install-drivers.ps1 (as Administrator) to load
     every virtio driver (display, network, balloon, serial, ...).
     Keyboard/mouse/USB are built into Windows already.
  3. Lock again (optional until reboot):
     sudo umount $MOUNTPOINT && sudo cryptsetup close vault

EOF
}

# ----------------------------------------------------------------- commands
cmd_install() {
    check_deps
    load_conf
    printf 'Container path [%s]: ' "$CONTAINER"; read -r ans; CONTAINER="${ans:-$CONTAINER}"
    case "$CONTAINER" in *.mp4) ;; *) warn "Tip: an .mp4 extension is what makes it 'a video'." ;; esac
    printf 'Size (e.g. 40G) [%s]: ' "$SIZE"; read -r ans; SIZE="${ans:-$SIZE}"
    printf 'Mount point [%s]: ' "$MOUNTPOINT"; read -r ans; MOUNTPOINT="${ans:-$MOUNTPOINT}"

    tui_select "Encrypt the container?" "Yes" "No"
    case "$TUI_VALUE" in No) ENCRYPT=no ;; *) ENCRYPT=yes ;; esac
    if [ "$ENCRYPT" = yes ]; then
        PASSPHRASE="$(read_passphrase)"
    else
        warn "Unencrypted mode: the .mp4 will only be disguised by its name."
        PASSPHRASE=""
    fi
    container_create
    save_conf
    container_open
    PASSPHRASE=""
    download_extras
    # install the custom_win helper (renames the .mp4 container)
    if [ -f "$SCRIPT_DIR/extras/custom_win" ] && command -v sudo >/dev/null; then
        sudo install -m 755 "$SCRIPT_DIR/extras/custom_win" /usr/local/bin/custom_win \
            || warn "Could not install the custom_win helper."
    fi
    vms_conf_init
    local more=y
    while [ "$more" = y ] || [ "$more" = Y ]; do
        add_os_entry
        printf 'Add another OS? [y/N]: '; read -r more; more="${more:-n}"
    done
    write_launcher
    write_bypass_helper
    write_driver_script
    install_open_handler
    install_cryptsetup_wrapper
    save_conf
    print_next_steps
}

cmd_update() {
    check_deps
    load_conf
    if git -C "$SCRIPT_DIR" rev-parse --git-dir >/dev/null 2>&1; then
        msg "Pulling the latest hidden-vm"
        git -C "$SCRIPT_DIR" pull --ff-only
    else
        warn "Not a git checkout - skipping pull"
    fi
    install_open_handler
    install_cryptsetup_wrapper
    if vault_mounted; then
        vms_conf_init
        write_launcher
        write_bypass_helper
        write_driver_script
    else
        warn "Vault not mounted - only the local scripts were updated."
        warn "Open it (double-click the .mp4, or cryptsetup open + mount) and the launcher refreshes automatically."
    fi
}

# Refresh the generated launcher inside an already-mounted vault from this
# checkout, without pulling from git. Used by hidden-vm-open after it mounts.
cmd_refresh() {
    load_conf
    vault_mounted || die "Vault not mounted at $MOUNTPOINT."
    vms_conf_init
    write_launcher
    write_bypass_helper
    write_driver_script
    msg "Refreshed launcher in $MOUNTPOINT"
}

cmd_delete() {
    load_conf
    [ -e "$CONTAINER" ] || die "$CONTAINER does not exist."
    printf 'This will unmount and CLOSE %s.\n' "$CONTAINER"
    printf 'Type DELETE to continue: '; read -r ans
    [ "$ans" = DELETE ] || die "Aborted."
    if [ -e /dev/mapper/vault ] || mountpoint -q "$MOUNTPOINT" 2>/dev/null; then
        container_close
    fi
    printf 'Also destroy the container file itself? [y/N]: '; read -r ans
    if [ "$ans" = y ] || [ "$ans" = Y ]; then
        rm -f "$CONTAINER"
        msg "Container deleted."
        rm -f "$CONF"
    else
        msg "Container kept at $CONTAINER (now closed)."
    fi
}

cmd_unsupported() {
    load_conf
    if [ "${1:-}" = on ] || [ "${1:-}" = off ]; then
        UNSUPPORTED="$1"
    elif [ "$UNSUPPORTED" = on ]; then
        UNSUPPORTED=off
    else
        UNSUPPORTED=on
    fi
    save_conf
    msg "Unsupported mode: $UNSUPPORTED"
    if vault_mounted; then
        write_bypass_helper
    else
        warn "Vault not mounted - bypass.cmd will be written next time it is."
    fi
}

cmd_status() {
    load_conf
    echo "hidden-vm $VERSION"
    echo "platform   : $OS ($HOST_ARCH -> $GUEST_ARCH guest)"
    echo "container  : $CONTAINER"
    echo "mountpoint : $MOUNTPOINT"
    echo "encrypted  : $ENCRYPT"
    echo "unsupported: $UNSUPPORTED"
    if on_linux; then
        [ -e /dev/mapper/vault ] && echo "vault      : OPEN" || echo "vault      : closed"
    fi
    mountpoint -q "$MOUNTPOINT" 2>/dev/null && echo "mounted    : yes" || echo "mounted    : no"
}

menu() {
    while true; do
        load_conf
        echo
        printf '  \033[1mhidden-vm %s\033[0m - a computer inside a .mp4\n\n' "$VERSION"
        tui_select "  What do you want to do?" \
            "Install" "Update" "Delete" \
            "Unsupported mode (currently: $UNSUPPORTED)" "Status" "Quit"
        case "$TUI_VALUE" in
            Install) cmd_install ;;
            Update) cmd_update ;;
            Delete) cmd_delete ;;
            Unsupported*) cmd_unsupported ;;
            Status) cmd_status ;;
            Quit) exit 0 ;;
        esac
    done
}

case "${1:-menu}" in
    install)     cmd_install ;;
    update)      cmd_update ;;
    delete)      cmd_delete ;;
    unsupported) shift; cmd_unsupported "$@" ;;
    status)      cmd_status ;;
    refresh)     cmd_refresh ;;
    menu)        menu ;;
    -v|--version) echo "hidden-vm $VERSION" ;;
    *) die "Unknown command: $1 (use: install|update|delete|refresh|unsupported|status|menu)" ;;
esac
