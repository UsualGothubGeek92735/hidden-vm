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
for f in "$REPO/install.sh" "$REPO/release.sh" "$REPO"/extras/*.sh "$REPO/extras/cryptsetup-wrapper"; do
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
printf '#!/bin/sh\necho "STUB GDK_BACKEND=${GDK_BACKEND:-} : $*"\n' > "$TMP/bin/qemu-system-aarch64"
chmod +x "$TMP/bin/qemu-system-aarch64"

msg()  { :; }
warn() { :; }
MOUNTPOINT="$TMP/vault"
eval "$(awk '/^write_launcher\(\)/{f=1} f && /multi-OS registry/{exit} f' "$REPO/install.sh")"
write_launcher >/dev/null 2>&1
if bash -n "$TMP/vault/launch-vm.sh"; then ok "generated launcher syntax"; else bad "generated launcher syntax"; fi

L=(env PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" HIDDEN_VM_LABWC_FORCE=1 HIDDEN_VM_RELOAD=0 XRES=1600 YRES=900 DISPLAY= GDK_BACKEND= "$TMP/vault/launch-vm.sh")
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
if ! echo "$out" | grep -q 'gl=on' && echo "$out" | grep -q 'STUB GDK_BACKEND= :'; then
    ok "no X display: plain GTK display, GDK backend untouched"
else
    bad "no-X display default: $out"
fi

# Smooth display: with an X server (DISPLAY + its socket) use GTK's OpenGL
# display on GDK's X11 backend (X11 or XWayland; native-Wayland GL crashes
# on labwc). GL=0 opts out; a missing socket falls back to the plain display.
mkdir -p "$TMP/x11"; : > "$TMP/x11/X77"
xd=(env PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" HIDDEN_VM_LABWC_FORCE=1 HIDDEN_VM_RELOAD=0 XRES=1600 YRES=900 DISPLAY=:77 HIDDEN_VM_X11_SOCK_DIR="$TMP/x11")
out=$("${xd[@]}" GDK_BACKEND= "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
if echo "$out" | grep -q 'STUB GDK_BACKEND=x11 :' \
   && echo "$out" | grep -q -- '-display gtk,gl=on,zoom-to-fit=on,show-menubar=off'; then
    ok "X display: OpenGL GTK display via GDK X11 backend (smooth 60 FPS path)"
else
    bad "X display GL launcher args: $out"
fi
out=$("${xd[@]}" GL=0 GDK_BACKEND= "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
if ! echo "$out" | grep -q 'gl=on' && echo "$out" | grep -q 'STUB GDK_BACKEND= :' \
   && echo "$out" | grep -q -- '-display gtk,zoom-to-fit=on,show-menubar=off'; then
    ok "GL=0 falls back to the plain GTK display"
else
    bad "GL=0 fallback: $out"
fi
out=$(env PATH="$TMP/bin:$PATH" XDG_CONFIG_HOME="$TMP/cfg" HIDDEN_VM_LABWC_FORCE=1 HIDDEN_VM_RELOAD=0 XRES=1600 YRES=900 DISPLAY=:78 HIDDEN_VM_X11_SOCK_DIR="$TMP/x11" GDK_BACKEND= "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
if ! echo "$out" | grep -q 'gl=on' && echo "$out" | grep -q 'STUB GDK_BACKEND= :'; then
    ok "DISPLAY without an X socket: plain GTK display, no forced GDK backend"
else
    bad "missing X socket fallback: $out"
fi
out=$("${xd[@]}" QEMU_DISPLAY=sdl GDK_BACKEND= "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
echo "$out" | grep -q -- '-display sdl,zoom-to-fit=on,show-menubar=off' && ok "QEMU_DISPLAY=sdl still supported" || bad "QEMU_DISPLAY=sdl: $out"
if grep -q 'hidden-vm launcher format 2' "$TMP/vault/launch-vm.sh"; then
    ok "launcher carries the format 2 marker (old vaults refresh on open)"
else
    bad "launcher format marker missing"
fi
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
  "-A mount "*) : > "$TESTSTATE/mounted"; exit 0 ;;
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
    HIDDEN_VM_OPEN_MARKER="$TMP/marker" HIDDEN_VM_MAPPER_DIR="$TMP/devmap" "$REPO/extras/hidden-vm-open" "$H/holiday.mp4" 2>&1)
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
    HIDDEN_VM_OPEN_MARKER="$TMP/marker" HIDDEN_VM_MAPPER_DIR="$TMP/devmap" "$REPO/extras/hidden-vm-open" "$H/holiday.mp4" 2>&1)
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
echo "== cryptsetup wrapper: sudo cryptsetup open vault =="
W="$TMP/wrap"
mkdir -p "$W/home/.config/hidden-vm" "$W/home/.local/bin" "$W/home/vault" "$W/bin" "$W/dev" "$W/state" "$W/inst"
touch "$W/home/holiday.mp4" "$W/other.mp4"
cat > "$W/home/.config/hidden-vm/settings.conf" <<EOF
CONTAINER="$W/home/holiday.mp4"
MOUNTPOINT="$W/home/vault"
SIZE="40G"
UNSUPPORTED="off"
ENCRYPT="yes"
EOF
printf '#!/bin/sh\nexit 0\n' > "$W/home/.local/bin/hidden-vm-open"; chmod +x "$W/home/.local/bin/hidden-vm-open"
# point the wrapper's real-binary lookup at a stub (everything else unchanged)
sed 's#^for c in /usr/sbin/cryptsetup .*#for c in "${TEST_REAL:?}"; do#' "$REPO/extras/cryptsetup-wrapper" > "$W/wrapper"
chmod +x "$W/wrapper"
REAL_ID="$(command -v id)"
cat > "$W/bin/real-cryptsetup" <<'EOF'
#!/bin/sh
echo "REAL: $*" >> "$TESTLOG"
[ "${REAL_RC:-0}" = 0 ] || exit "$REAL_RC"
case " $* " in *" --key-file "*|*" --test-passphrase "*) exit 0 ;; esac
case " $* " in *"$TEST_CONTAINER vault "*) : > "$TESTDEV" ;; esac
exit 0
EOF
cat > "$W/bin/getent" <<'EOF'
#!/bin/sh
if [ "$1" = passwd ] && [ "$2" = testuser ]; then
    printf 'testuser:x:4242:4343::%s:%s/bin/sh\n' "$TESTHOME" "$TESTHOME"
else
    exit 2
fi
EOF
cat > "$W/bin/id" <<EOF
#!/bin/sh
case "\$1 \$2" in
    "-u testuser") echo 4242 ;;
    "-g testuser") echo 4343 ;;
    *) exec "$REAL_ID" "\$@" ;;
esac
EOF
cat > "$W/bin/mountpoint" <<'EOF'
#!/bin/sh
[ "${1:-}" = -q ] && shift
[ -f "$TESTSTATE/mounted" ]
EOF
cat > "$W/bin/mount" <<'EOF'
#!/bin/sh
echo "MOUNT: $*" >> "$TESTLOG"
: > "$TESTSTATE/mounted"
exit 0
EOF
cat > "$W/bin/chown" <<'EOF'
#!/bin/sh
echo "CHOWN: $*" >> "$TESTLOG"
exit 0
EOF
cat > "$W/bin/runuser" <<'EOF'
#!/bin/sh
echo "RUNUSER: $*" >> "$TESTLOG"
exit 0
EOF
chmod +x "$W/bin/"* "$W/wrapper"
wrun() {
    env -u SUDO_USER -u DISPLAY -u WAYLAND_DISPLAY PATH="$W/bin:/usr/bin:/bin" \
        TEST_REAL="$W/bin/real-cryptsetup" TESTLOG="$W/log" TESTSTATE="$W/state" \
        TESTDEV="$W/dev/vault" TESTHOME="$W/home" TEST_CONTAINER="$W/home/holiday.mp4" \
        HIDDEN_VM_MAPPER_DIR="$W/dev" XDG_RUNTIME_DIR="$W/rt" "$@" 2>&1
    local rc=$?
    sleep 0.4
    return $rc
}

: > "$W/log"
out=$(wrun SUDO_USER=testuser "$W/wrapper" open vault || true)
if grep -qx "REAL: open $W/home/holiday.mp4 vault" "$W/log" \
   && grep -qx "MOUNT: $W/dev/vault $W/home/vault" "$W/log" \
   && grep -qx "CHOWN: 4242:4343 $W/home/vault" "$W/log" \
   && grep -q "RUNUSER: -u testuser -- env .*hidden-vm-open $W/home/holiday.mp4" "$W/log" \
   && echo "$out" | grep -q "mounted $W/home/vault" \
   && echo "$out" | grep -q "starting the VM"; then
    ok "shorthand 'open vault' unlocks as configured container, mounts, starts VM as user"
else
    bad "wrapper shorthand: rc=$? out=[$out] log=[$(cat "$W/log")]"
fi

: > "$W/log"
wrun SUDO_USER=testuser "$W/wrapper" open --key-file - "$W/home/holiday.mp4" vault >/dev/null || true
wrun SUDO_USER=testuser "$W/wrapper" open --test-passphrase "$W/home/holiday.mp4" vault >/dev/null || true
wrun SUDO_USER=testuser "$W/wrapper" open -d - "$W/home/holiday.mp4" vault >/dev/null || true
if grep -qx "REAL: open --key-file - $W/home/holiday.mp4 vault" "$W/log" \
   && grep -qx "REAL: open --test-passphrase $W/home/holiday.mp4 vault" "$W/log" \
   && grep -qx "REAL: open -d - $W/home/holiday.mp4 vault" "$W/log" \
   && [ "$(grep -cE '^(MOUNT|CHOWN|RUNUSER):' "$W/log")" = 0 ]; then
    ok "opens with --key-file/-d/--test-passphrase pass straight through (handler/installer stay clean)"
else
    bad "key-file passthrough log=[$(cat "$W/log")]"
fi

rm -f "$W/dev/vault" "$W/state/mounted"; : > "$W/log"
out=$(wrun SUDO_USER=testuser "$W/wrapper" open "$W/home/holiday.mp4" vault || true)
if grep -q '^REAL: open ' "$W/log" && grep -q '^MOUNT: ' "$W/log" && grep -q '^RUNUSER: ' "$W/log"; then
    ok "full form 'open <container> vault' is hooked too"
else
    bad "wrapper full form: out=[$out] log=[$(cat "$W/log")]"
fi

: > "$W/log"
out=$(wrun SUDO_USER=testuser "$W/wrapper" open vault || true)
if ! grep -q '^REAL:' "$W/log" && ! grep -q '^MOUNT:' "$W/log" && grep -q '^RUNUSER: -u testuser ' "$W/log"; then
    ok "already open + mounted: no unlock or mount, just starts the VM"
else
    bad "wrapper already-open shortcut: out=[$out] log=[$(cat "$W/log")]"
fi

rm -f "$W/state/mounted"; : > "$W/log"
out=$(wrun SUDO_USER=testuser "$W/wrapper" open vault || true)
if ! grep -q '^REAL:' "$W/log" && grep -q '^MOUNT: ' "$W/log" && grep -q '^RUNUSER: ' "$W/log"; then
    ok "already open but unmounted: mounts and starts the VM"
else
    bad "wrapper already-open unmounted: out=[$out] log=[$(cat "$W/log")]"
fi

: > "$W/log"
wrun SUDO_USER=testuser "$W/wrapper" open "$W/home/holiday.mp4" data >/dev/null || true
wrun SUDO_USER=testuser "$W/wrapper" open "$W/other.mp4" vault >/dev/null || true
wrun SUDO_USER=testuser "$W/wrapper" close vault >/dev/null || true
wrun SUDO_USER=testuser "$W/wrapper" isLuks "$W/home/holiday.mp4" >/dev/null || true
if grep -qx "REAL: open $W/home/holiday.mp4 data" "$W/log" \
   && grep -qx "REAL: open $W/other.mp4 vault" "$W/log" \
   && grep -qx "REAL: close vault" "$W/log" \
   && grep -qx "REAL: isLuks $W/home/holiday.mp4" "$W/log" \
   && ! grep -qE '^(MOUNT|CHOWN|RUNUSER):' "$W/log"; then
    ok "other mappings, other containers, close and isLuks pass straight through"
else
    bad "wrapper passthrough: log=[$(cat "$W/log")]"
fi

: > "$W/log"
wrun "$W/wrapper" open vault >/dev/null || true
wrun SUDO_USER=root "$W/wrapper" open vault >/dev/null || true
if [ "$(grep -cx 'REAL: open vault' "$W/log")" = 2 ] && ! grep -qE '^(MOUNT|CHOWN|RUNUSER):' "$W/log"; then
    ok "without SUDO_USER (root scripts) and as root: stock cryptsetup only"
else
    bad "wrapper root/no-user passthrough: log=[$(cat "$W/log")]"
fi

rm -f "$W/dev/vault" "$W/state/mounted"; : > "$W/log"
if out=$(wrun SUDO_USER=testuser REAL_RC=1 "$W/wrapper" open vault); then rc=0; else rc=$?; fi
if [ "$rc" = 1 ] && grep -qx "REAL: open $W/home/holiday.mp4 vault" "$W/log" && ! grep -qE '^(MOUNT|CHOWN|RUNUSER):' "$W/log"; then
    ok "failed unlock returns cryptsetup's exit code and starts nothing"
else
    bad "wrapper failure: rc=$rc out=[$out] log=[$(cat "$W/log")]"
fi

# install_cryptsetup_wrapper: installs to the target path (stubbed as root) and
# never overwrites a cryptsetup it did not install.
(
    eval "$(sed -n '/^install_cryptsetup_wrapper()/,/^}/p' "$REPO/install.sh")"
    msg() { printf '%s\n' "$*"; }
    warn() { echo "WARN: $*"; }
    id() { echo 0; }
    SCRIPT_DIR="$REPO"
    HIDDEN_VM_CRYPT_WRAPPER_PATH="$W/inst/cryptsetup" install_cryptsetup_wrapper
) > "$W/install.log" 2>&1 || true
if [ -x "$W/inst/cryptsetup" ] && grep -q 'hidden-vm cryptsetup wrapper' "$W/inst/cryptsetup" \
   && grep -q 'Installed cryptsetup wrapper' "$W/install.log"; then
    ok "install_cryptsetup_wrapper installs /usr/local/bin/cryptsetup"
else
    bad "wrapper install: $(cat "$W/install.log")"
fi
printf '#!/bin/sh\necho foreign\n' > "$W/inst/foreign"; chmod +x "$W/inst/foreign"
(
    eval "$(sed -n '/^install_cryptsetup_wrapper()/,/^}/p' "$REPO/install.sh")"
    msg() { printf '%s\n' "$*"; }
    warn() { echo "WARN: $*"; }
    id() { echo 0; }
    SCRIPT_DIR="$REPO"
    HIDDEN_VM_CRYPT_WRAPPER_PATH="$W/inst/foreign" install_cryptsetup_wrapper
) > "$W/install2.log" 2>&1 || true
if grep -q 'echo foreign' "$W/inst/foreign" && grep -q 'leaving it alone' "$W/install2.log"; then
    ok "install_cryptsetup_wrapper leaves a foreign /usr/local/bin/cryptsetup alone"
else
    bad "wrapper install overwrote foreign file: $(cat "$W/install2.log")"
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
