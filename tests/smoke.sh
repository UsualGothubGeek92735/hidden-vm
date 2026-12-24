#!/usr/bin/env bash
# hidden-vm smoke test - runs everything that can be tested without root.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
ok()   { echo "PASS  $*"; pass=$((pass+1)); }
bad()  { echo "FAIL  $*"; fail=$((fail+1)); }

echo "== syntax checks =="
for f in "$REPO/install.sh" "$REPO/release.sh" "$REPO"/extras/*.sh; do
    if bash -n "$f"; then ok "syntax $(basename "$f")"; else bad "syntax $(basename "$f")"; fi
done

echo
echo "== tui_select navigation =="
eval "$(sed -n '/^tui_select()/,/^}/p' "$REPO/install.sh")"
t() {  # desc, keys, expected
    tui_select "pick" alpha beta gamma < <(printf '%b' "$2") >/dev/null 2>&1
    if [ "$TUI_VALUE" = "$3" ]; then ok "$1 -> $TUI_VALUE"; else bad "$1: wanted $3 got ${TUI_VALUE:-none}"; fi
}
t "enter picks first"     '\n'       alpha
t "d d enter picks third" 'dd\n'     gamma
t "a wraps to last"       'a\n'      gamma
t "arrow right"           '\x1b[C\n' beta
t "arrow left wraps"      '\x1b[D\n' gamma

echo
echo "== launcher generation + boot menu (stub QEMU) =="
mkdir -p "$TMP/vault" "$TMP/bin" "$TMP/cfg/labwc"
printf 'windows|disk-windows.qcow2|Win11_test.iso\nlinux|disk-linux.qcow2|debian_test.iso\n' > "$TMP/vault/vms.conf"
touch "$TMP/vault/Win11_test.iso" "$TMP/vault/debian_test.iso" "$TMP/windows-tools.iso"
# pre-existing labwc config must be preserved when the fullscreen rule is added
printf '<labwc_config><theme><name>keepme</name></theme></labwc_config>\n' > "$TMP/cfg/labwc/rc.xml"
# an "installed" disk has allocated data; a fresh blank qcow2 has none
for os in windows linux; do
    qemu-img create -q -f qcow2 "$TMP/vault/disk-$os.qcow2" 1M
    qemu-io -c 'write -P 0xaa 0 4096' "$TMP/vault/disk-$os.qcow2" >/dev/null
done
printf '#!/bin/sh\necho "STUB: $*"\n' > "$TMP/bin/qemu-system-aarch64"
chmod +x "$TMP/bin/qemu-system-aarch64"

msg()  { :; }
warn() { :; }
MOUNTPOINT="$TMP/vault"
eval "$(awk '/^write_launcher\(\)/{f=1} f && /multi-OS registry/{exit} f' "$REPO/install.sh")"
write_launcher >/dev/null 2>&1
if bash -n "$TMP/vault/launch-vm.sh"; then ok "generated launcher syntax"; else bad "generated launcher syntax"; fi

L=(env PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" HIDDEN_VM_LABWC_FORCE=1 HIDDEN_VM_RELOAD=0 XRES=1600 YRES=900 "$TMP/vault/launch-vm.sh")
out=$("${L[@]}" </dev/null 2>&1)
echo "$out" | grep -q "Booting: windows" && ok "default entry = windows" || bad "default entry: $out"
echo "$out" | grep -q "Win11_test.iso" && ok "windows ISO attached" || bad "windows ISO not attached"
echo "$out" | grep -q "id=tools" && bad "tools CD attached on normal boot" || ok "tools CD left out on normal boot"
echo "$out" | grep -q 'virtio-blk-pci,drive=hd0,bootindex=0' && ok "OS disk bootindex 0" || bad "OS disk bootindex: $out"
echo "$out" | grep -q 'virtio-gpu-pci,xres=1600,yres=900' && ok "GPU matches host resolution 1600x900" || bad "GPU resolution args missing: $out"
echo "$out" | grep -q -- '-full-screen' && bad "windowed default still fullscreen: $out" || ok "windowed by default (no -full-screen)"
echo "$out" | grep -q 'show-menubar=off' && ok "QEMU menu bar hidden" || bad "menubar not disabled: $out"
echo "$out" | grep -q -- '-m 2560M' && echo "$out" | grep -q -- '-smp 3' && ok "defaults 2560M RAM / 3 vCPUs" || bad "memory/cpu defaults: $out"
echo "$out" | grep -q 'uefi_vars.fd' && bad "writable pflash varstore attached by default" || ok "volatile UEFI vars by default (snapshot-safe)"
if ! grep -q 'ToggleFullscreen' "$TMP/cfg/labwc/rc.xml" && grep -q '<name>keepme</name>' "$TMP/cfg/labwc/rc.xml"; then
    ok "windowed mode adds no labwc fullscreen rule, existing config kept"
else
    bad "labwc rc.xml windowed merge: $(cat "$TMP/cfg/labwc/rc.xml")"
fi
sum1=$(cksum "$TMP/cfg/labwc/rc.xml")

out=$("${L[@]}" linux </dev/null 2>&1)
echo "$out" | grep -q "Booting: linux" && ok "explicit entry = linux" || bad "explicit entry: $out"
echo "$out" | grep -q "debian_test.iso" && ok "linux ISO attached" || bad "linux ISO not attached"
sum2=$(cksum "$TMP/cfg/labwc/rc.xml")
[ "$sum1" = "$sum2" ] && ok "windowed rc.xml untouched on second run" || bad "labwc rc.xml changed on second windowed run"

out=$(env PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" HIDDEN_VM_LABWC_FORCE=1 HIDDEN_VM_RELOAD=0 XRES=1600 YRES=900 FULLSCREEN=1 "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
echo "$out" | grep -q -- '-full-screen' && ok "FULLSCREEN=1 opts into fullscreen" || bad "FULLSCREEN=1: $out"
if grep -q 'windowRule title="QEMU" matchOnce="true"' "$TMP/cfg/labwc/rc.xml" && grep -q 'name="ToggleFullscreen"' "$TMP/cfg/labwc/rc.xml" \
   && grep -q '<name>keepme</name>' "$TMP/cfg/labwc/rc.xml"; then
    ok "FULLSCREEN=1 adds labwc rule, existing config kept"
else
    bad "labwc rc.xml fullscreen merge: $(cat "$TMP/cfg/labwc/rc.xml")"
fi
sum3=$(cksum "$TMP/cfg/labwc/rc.xml")
out=$(env PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" HIDDEN_VM_LABWC_FORCE=1 HIDDEN_VM_RELOAD=0 XRES=1600 YRES=900 FULLSCREEN=1 "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
sum4=$(cksum "$TMP/cfg/labwc/rc.xml")
[ "$sum3" = "$sum4" ] && [ "$(grep -c '<windowRule ' "$TMP/cfg/labwc/rc.xml" || true)" = 1 ] && ok "labwc fullscreen rule is idempotent" || bad "labwc rc.xml changed on second fullscreen run"

out=$("${L[@]}" linux </dev/null 2>&1)
if ! grep -q 'ToggleFullscreen' "$TMP/cfg/labwc/rc.xml" && grep -q '<name>keepme</name>' "$TMP/cfg/labwc/rc.xml"; then
    ok "windowed launch removes old QEMU fullscreen rule"
else
    bad "labwc fullscreen rule not removed: $(cat "$TMP/cfg/labwc/rc.xml")"
fi

out=$(env PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" HIDDEN_VM_LABWC_FORCE=1 HIDDEN_VM_RELOAD=0 XRES=1600 YRES=900 TOOLS=1 "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
echo "$out" | grep -q "usb-storage,drive=tools,bootindex=9" && ok "TOOLS=1 attaches helper CD" || bad "TOOLS=1: $out"

printf 'fresh|disk-fresh.qcow2|fresh.iso\n' >> "$TMP/vault/vms.conf"
touch "$TMP/vault/fresh.iso"
out=$("${L[@]}" fresh </dev/null 2>&1)
echo "$out" | grep -q "usb-storage,drive=tools,bootindex=9" && echo "$out" | grep -q "Tools CD attached" && ok "blank disk auto-enables first-install helper CD" || bad "auto install mode: $out"

out=$(env PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" HIDDEN_VM_LABWC_FORCE=1 HIDDEN_VM_RELOAD=0 XRES=1600 YRES=900 INSTALL=1 "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
echo "$out" | grep -q "usb-storage,drive=tools,bootindex=9" && ok "INSTALL=1 attaches helper CD" || bad "INSTALL=1: $out"

out=$(env PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" HIDDEN_VM_LABWC_FORCE=1 HIDDEN_VM_RELOAD=0 XRES=1600 YRES=900 NOVARS=0 "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
echo "$out" | grep -q 'uefi_vars.fd' && ok "NOVARS=0 opts into persistent UEFI vars" || bad "NOVARS=0: $out"

out=$("${L[@]}" nope </dev/null 2>&1 || true)
echo "$out" | grep -q "Unknown OS" && ok "unknown entry rejected" || bad "unknown entry not rejected"

echo
echo "== unencrypted container creation =="
on_linux() { true; }
ENCRYPT=no CONTAINER="$TMP/plain.mp4" SIZE=32M PASSPHRASE=""
eval "$(sed -n '/^container_create()/,/^}/p' "$REPO/install.sh")"
if container_create >/dev/null 2>&1 && file "$TMP/plain.mp4" | grep -q ext4; then
    ok "plain .mp4 contains ext4"
else
    bad "plain .mp4 creation"
fi

echo
echo "== random passphrase =="
eval "$(sed -n '/^random_passphrase()/,/^}/p' "$REPO/install.sh")"
p1=$(random_passphrase); p2=$(random_passphrase)
[ ${#p1} -eq 20 ] && [ "$p1" != "$p2" ] && ok "rpp: 20 chars, unique ($p1)" || bad "rpp generation"

echo
echo "== open-file handler =="
H="$TMP/home"
mkdir -p "$H/.config/hidden-vm" "$H/vault" "$TMP/hbin" "$TMP/hstate"
touch "$H/holiday.mp4"
cat > "$H/.config/hidden-vm/settings.conf" <<EOF
CONTAINER="$H/holiday.mp4"
MOUNTPOINT="$H/vault"
SIZE="40G"
UNSUPPORTED="off"
ENCRYPT="yes"
EOF
cat > "$H/vault/launch-vm.sh" <<'EOF'
#!/bin/sh
echo "LAUNCHED FULLSCREEN=${FULLSCREEN:-unset} PWD=$PWD" >> "$HOME/launch.log"
EOF
chmod +x "$H/vault/launch-vm.sh"
mkdir -p "$H/.config/labwc"
cat > "$H/.config/labwc/rc.xml" <<'EOF'
<?xml version="1.0"?>
<labwc_config>
  <windowRules>
    <windowRule title="QEMU" matchOnce="true">
      <action name="ToggleFullscreen" />
    </windowRule>
  </windowRules>
  <keyboard><name>keepme</name></keyboard>
</labwc_config>
EOF
cat > "$TMP/hbin/zenity" <<'EOF'
#!/bin/sh
case "$*" in
  *--error*) echo "ERRBOX: $*" >> "$TESTLOG"; exit 0 ;;
  *--password*)
      case "$*" in
        *"login password"*) echo "sudopw" ;;
        *) echo "vaultpw" ;;
      esac ;;
esac
EOF
mkdir -p "$TMP/runtime"; chmod 700 "$TMP/runtime"
cat > "$TMP/hbin/sudo" <<'EOF'
#!/bin/sh
echo "SUDO: $*" >> "$TESTLOG"
case "$*" in
  "-n true") [ -f "$TESTSTATE/sudo_ok" ] && exit 0 || exit 1 ;;
  "-A -v")
      pw=$("${SUDO_ASKPASS:?}") || exit 1
      if [ "$pw" = "sudopw" ]; then : > "$TESTSTATE/sudo_ok"; exit 0; fi; exit 1 ;;
  "-A cryptsetup open"*)
      [ "$("${SUDO_ASKPASS:?}")" = "sudopw" ] || exit 1
      read -r pw; if [ "$pw" = "vaultpw" ]; then : > "$TESTSTATE/luks_open"; exit 0; fi; exit 1 ;;
  "-A mount /dev/mapper/vault"*) : > "$TESTSTATE/mounted"; exit 0 ;;
  "-A chown"*|"-A umount"*|"-A cryptsetup close"*|"-A mount "*) exit 0 ;;
  *) exit 0 ;;
esac
EOF
cat > "$TMP/hbin/mountpoint" <<'EOF'
#!/bin/sh
[ -f "$TESTSTATE/mounted" ]
EOF
cat > "$TMP/hbin/findmnt" <<'EOF'
#!/bin/sh
echo 77
EOF
cat > "$TMP/hbin/pgrep" <<'EOF'
#!/bin/sh
[ "$1" = "-x" ] && [ -f "$TESTSTATE/labwc_running" ] && exit 0
exit 1
EOF
cat > "$TMP/hbin/pkill" <<'EOF'
#!/bin/sh
echo "PKILL: $*" >> "$TESTLOG"
EOF
cat > "$TMP/hbin/notify-send" <<'EOF'
#!/bin/sh
echo "NOTIFY: $*" >> "$TESTLOG"
EOF
chmod +x "$TMP/hbin/"*
TESTLOG="$TMP/handler.log"; TESTSTATE="$TMP/hstate"
export TESTLOG TESTSTATE
: > "$TESTSTATE/labwc_running"
touch "$TESTLOG"
out=$(env HOME="$H" XDG_CONFIG_HOME="$H/.config" XDG_STATE_HOME="$H/.local/state" XDG_RUNTIME_DIR="$TMP/runtime" \
    PATH="$TMP/hbin:$PATH" DISPLAY=:99 WAYLAND_DISPLAY= HIDDEN_VM_OPEN_LOCK="$TMP/lock" \
    HIDDEN_VM_OPEN_MARKER="$TMP/marker" "$REPO/extras/hidden-vm-open" "$H/holiday.mp4" 2>&1)
if grep -q 'SUDO: -A cryptsetup open --key-file -' "$TESTLOG" \
   && grep -q 'LAUNCHED FULLSCREEN=0 PWD=.*/home/vault' "$H/launch.log" \
   && grep -q 'unlocked and mounted' "$H/.local/state/hidden-vm/open.log" \
   && [ -z "$(find "$TMP/runtime" -name 'askpass*' 2>/dev/null)" ] \
   && ! grep -q 'ToggleFullscreen' "$H/.config/labwc/rc.xml" \
   && grep -q '<name>keepme</name>' "$H/.config/labwc/rc.xml" \
   && grep -q 'PKILL: -HUP -x labwc' "$TESTLOG"; then
    ok "open handler unlocks via askpass, mounts, drops stale fullscreen rule and starts the VM windowed"
else
    bad "open handler first run: $out / $(cat "$TESTLOG") / $(cat "$H/launch.log" 2>/dev/null)"
fi
n_before=$(grep -c 'cryptsetup open' "$TESTLOG" || true)
out=$(env HOME="$H" XDG_CONFIG_HOME="$H/.config" XDG_STATE_HOME="$H/.local/state" XDG_RUNTIME_DIR="$TMP/runtime" \
    PATH="$TMP/hbin:$PATH" DISPLAY=:99 WAYLAND_DISPLAY= HIDDEN_VM_OPEN_LOCK="$TMP/lock" \
    HIDDEN_VM_OPEN_MARKER="$TMP/marker" "$REPO/extras/hidden-vm-open" "$H/holiday.mp4" 2>&1)
n_after=$(grep -c 'cryptsetup open' "$TESTLOG" || true)
if [ "$n_before" = "$n_after" ] && [ "$(grep -c 'LAUNCHED FULLSCREEN=0' "$H/launch.log")" = 2 ]; then
    ok "opening again while mounted needs no passphrase"
else
    bad "open handler second run: $out / $(cat "$TESTLOG")"
fi

echo
echo "== desktop integration =="
H2="$TMP/home2"; mkdir -p "$H2/.config"
msg() { :; }
SCRIPT_DIR="$REPO"
eval "$(sed -n '/^install_open_handler()/,/^}/p' "$REPO/install.sh")"
if XDG_CONFIG_HOME="$H2/.config" HOME="$H2" install_open_handler >/dev/null 2>&1 \
   && [ -x "$H2/.local/bin/hidden-vm-open" ] \
   && [ -f "$H2/.local/share/mime/packages/hidden-vm.xml" ] \
   && grep -qx 'MimeType=application/x-hidden-vm;' "$H2/.local/share/applications/hidden-vm-open.desktop" \
   && grep -q 'application/x-hidden-vm=hidden-vm-open.desktop' "$H2/.config/mimeapps.list"; then
    ok "desktop MIME handler installed and registered"
else
    bad "desktop integration install: $(ls -R "$H2" 2>/dev/null | head -20)"
fi
# real videos must keep their own handler (the vault handler only claims x-hidden-vm)
if ! grep -Eq 'video/mp4|application/x-raw-disk-image' "$H2/.local/share/applications/hidden-vm-open.desktop"; then
    ok "vault handler does not hijack real MP4 videos"
else
    bad "vault handler claims video/mp4: $(cat "$H2/.local/share/applications/hidden-vm-open.desktop")"
fi

echo
echo "== dependency check + auto-install =="
eval "$(awk '/^on_linux\(\)/{f=1} /^check_deps_macos\(\)/{f=0} f' "$REPO/install.sh")"
eval "$(awk '/^check_deps\(\) \{/{f=1} f{print} f&&/^\}/{exit}' "$REPO/install.sh")"
has_word() { case " $1 " in *" $2 "*) return 0 ;; *) return 1 ;; esac; }
OS=linux; GUEST_ARCH=aarch64
unset DISPLAY WAYLAND_DISPLAY
p=$(linux_package_list apt-get)
if has_word "$p" cryptsetup-bin && has_word "$p" qemu-utils && has_word "$p" qemu-system-arm \
   && has_word "$p" qemu-system-gui && has_word "$p" qemu-efi-aarch64 && has_word "$p" genisoimage \
   && has_word "$p" python3 && has_word "$p" curl && ! has_word "$p" ovmf; then
    ok "apt aarch64 package list (QEMU arm, GUI module, AAVMF firmware)"
else
    bad "apt aarch64 packages: $p"
fi
GUEST_ARCH=x86_64
p=$(linux_package_list apt-get)
if has_word "$p" qemu-system-x86 && has_word "$p" qemu-system-gui && has_word "$p" ovmf \
   && ! has_word "$p" qemu-system-arm && ! has_word "$p" qemu-efi-aarch64; then
    ok "apt x86_64 package list (QEMU x86, GUI module, OVMF firmware)"
else
    bad "apt x86_64 packages: $p"
fi
p=$(linux_package_list dnf)
if has_word "$p" cryptsetup && has_word "$p" qemu-img && has_word "$p" curl && has_word "$p" python3; then
    ok "dnf package list (basic deps)"
else
    bad "dnf packages: $p"
fi
p=$(linux_package_list pacman)
if has_word "$p" cryptsetup && has_word "$p" qemu-base && has_word "$p" curl && has_word "$p" python; then
    ok "pacman package list (basic deps)"
else
    bad "pacman packages: $p"
fi
p=$(linux_package_list zypper)
if has_word "$p" cryptsetup && has_word "$p" qemu-tools && has_word "$p" curl && has_word "$p" python3; then
    ok "zypper package list (basic deps)"
else
    bad "zypper packages: $p"
fi
p=$(linux_package_list dnf)
has_word "$p" qemu-system-x86 && has_word "$p" edk2-ovmf && ok "dnf x86_64 firmware/QEMU" || bad "dnf x86_64: $p"
GUEST_ARCH=aarch64
p=$(linux_package_list pacman)
has_word "$p" qemu-base && has_word "$p" edk2-armvirt && ok "pacman aarch64 QEMU base + firmware" || bad "pacman aarch64: $p"

# fw candidates must include the launcher's paths (and the new distro paths)
if fw_candidates aarch64 | grep -q '/usr/share/AAVMF/AAVMF_CODE.fd' \
   && fw_candidates aarch64 | grep -q '/usr/share/edk2/aarch64/QEMU_CODE.fd' \
   && fw_candidates x86_64 | grep -q '/usr/share/OVMF/OVMF_CODE.fd' \
   && fw_candidates x86_64 | grep -q '/usr/share/edk2/ovmf/OVMF_CODE.fd'; then
    ok "firmware search paths (AAVMF, OVMF, edk2)"
else
    bad "firmware paths: $(fw_candidates aarch64) / $(fw_candidates x86_64)"
fi

# End-to-end check + auto-install with a fake apt-get / sudo and a PATH that
# has none of the required tools installed.
D="$TMP/deps"
mkdir -p "$D/bin" "$D"
ln -s "$(command -v id)" "$D/bin/id"
ln -s "$(command -v env)" "$D/bin/env"
cat > "$D/bin/sudo" <<'EOF'
#!/bin/bash
echo "SUDO: $*" >> "$TESTLOG"
exec "$@"
EOF
cat > "$D/bin/apt-get" <<'EOF'
#!/bin/bash
echo "APT: $*" >> "$TESTLOG"
if [ "${1:-}" = "install" ]; then
    for c in cryptsetup qemu-img curl mkfs.ext4 python3 unzip genisoimage qemu-system-aarch64 zenity; do
        printf '#!/bin/sh\nexit 0\n' > "$TESTBIN/$c"
        /bin/chmod +x "$TESTBIN/$c"
    done
    : > "$TESTFW"
fi
exit 0
EOF
chmod +x "$D/bin/sudo" "$D/bin/apt-get"
cat > "$D/run.sh" <<'EOF'
#!/bin/bash
D="$1"; REPO="$2"
set -uo pipefail
export TESTLOG="$D/apt.log" TESTFW="$D/fw.fd" TESTBIN="$D/bin"
eval "$(awk '/^on_linux\(\)/{f=1} /^check_deps_macos\(\)/{f=0} f' "$REPO/install.sh")"
eval "$(awk '/^check_deps\(\) \{/{f=1} f{print} f&&/^\}/{exit}' "$REPO/install.sh")"
msg() { echo "MSG: $*" >> "$D/output.log"; }
warn() { echo "WARN: $*" >> "$D/output.log"; }
die() { echo "DIE: $*" >> "$D/output.log"; exit 1; }
OS=linux; GUEST_ARCH=aarch64
firmware_found() { [ -f "$TESTFW" ]; }
export PATH="$D/bin"
# GUI desktop with no dialog tool: zenity is requested
DISPLAY=:99 WAYLAND_DISPLAY= linux_package_list apt-get > "$D/list_gui.txt"
# WSL gets no Linux desktop zenity requirement
OS=wsl DISPLAY=:99 WAYLAND_DISPLAY= linux_package_list apt-get > "$D/list_wsl.txt"
unset DISPLAY WAYLAND_DISPLAY
OS=linux
if check_deps; then echo "first-check-ok" >> "$D/result.txt"; fi
n1=0; while IFS= read -r l; do case "$l" in APT:*) n1=$((n1+1));; esac; done < "$TESTLOG"
if check_deps; then echo "second-check-ok" >> "$D/result.txt"; fi
n2=0; while IFS= read -r l; do case "$l" in APT:*) n2=$((n2+1));; esac; done < "$TESTLOG"
echo "apt-calls-before=$n1 after=$n2" >> "$D/result.txt"
EOF
chmod +x "$D/run.sh"
/bin/bash "$D/run.sh" "$D" "$REPO" >/dev/null 2>&1 || true
if grep -q 'Dependencies installed' "$D/output.log" && grep -q 'Dependencies OK' "$D/output.log" \
   && grep -q 'Missing dependencies: .*qemu-system-aarch64' "$D/output.log" \
   && grep -q 'UEFI firmware' "$D/output.log" \
   && grep -q 'APT: update -qq' "$D/apt.log" \
   && grep -q 'SUDO: env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends cryptsetup-bin' "$D/apt.log" \
   && grep -q 'qemu-system-arm qemu-system-gui qemu-efi-aarch64' "$D/apt.log" \
   && grep -q 'apt-calls-before=2 after=2' "$D/result.txt"; then
    ok "check_deps installs missing packages via apt-get (once), then reports OK"
else
    bad "check_deps auto-install: $(cat "$D/result.txt" 2>/dev/null) / $(cat "$D/output.log" 2>/dev/null) / $(cat "$D/apt.log" 2>/dev/null)"
fi
if grep -qw zenity "$D/list_gui.txt" && ! grep -qw zenity "$D/list_wsl.txt"; then
    ok "zenity requested only on graphical Linux desktops (not WSL)"
else
    bad "zenity deps: gui=[$(cat "$D/list_gui.txt" 2>/dev/null)] wsl=[$(cat "$D/list_wsl.txt" 2>/dev/null)]"
fi

# Windows setup-ISO helper accepts mkisofs when genisoimage is absent
mkdir -p "$TMP/iso/bin" "$TMP/iso/vault"
printf '#!/bin/sh\necho "MKISOFS $*" >> "$TESTLOG"\n' > "$TMP/iso/bin/mkisofs"
for tool in mktemp sed cp rm; do ln -s "$(command -v "$tool")" "$TMP/iso/bin/$tool"; done
chmod +x "$TMP/iso/bin/mkisofs"
TESTLOG="$TMP/iso/mkisofs.log"; export TESTLOG
(
    eval "$(awk '/^make_windows_tools_iso\(\)/{f=1} f{print} f&&/^\}/{exit}' "$REPO/install.sh")"
    msg() { :; }; warn() { echo "WARN: $*"; }
    SCRIPT_DIR="$REPO"; MOUNTPOINT="$TMP/iso/vault"; GUEST_ARCH=aarch64
    PATH="$TMP/iso/bin" make_windows_tools_iso >/dev/null 2>&1
) || true
if grep -q 'MKISOFS .*-J -R -V WINTOOLS' "$TESTLOG" 2>/dev/null; then
    ok "Windows tools ISO falls back to mkisofs"
else
    bad "mkisofs fallback: $(cat "$TESTLOG" 2>/dev/null)"
fi

echo
echo "-------------------------------------"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
