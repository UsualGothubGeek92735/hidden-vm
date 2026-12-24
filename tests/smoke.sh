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
echo "$out" | grep -q -- '-full-screen' && ok "fullscreen enabled by default" || bad "fullscreen not default: $out"
echo "$out" | grep -q 'show-menubar=off' && ok "QEMU menu bar hidden in fullscreen" || bad "menubar not disabled: $out"
echo "$out" | grep -q -- '-m 2560M' && echo "$out" | grep -q -- '-smp 3' && ok "defaults 2560M RAM / 3 vCPUs" || bad "memory/cpu defaults: $out"
echo "$out" | grep -q 'uefi_vars.fd' && bad "writable pflash varstore attached by default" || ok "volatile UEFI vars by default (snapshot-safe)"
if grep -q 'windowRule title="QEMU" matchOnce="true"' "$TMP/cfg/labwc/rc.xml" && grep -q 'name="ToggleFullscreen"' "$TMP/cfg/labwc/rc.xml" \
   && grep -q '<name>keepme</name>' "$TMP/cfg/labwc/rc.xml"; then
    ok "labwc fullscreen rule added, existing config kept"
else
    bad "labwc rc.xml merge: $(cat "$TMP/cfg/labwc/rc.xml")"
fi
sum1=$(cksum "$TMP/cfg/labwc/rc.xml")

out=$("${L[@]}" linux </dev/null 2>&1)
echo "$out" | grep -q "Booting: linux" && ok "explicit entry = linux" || bad "explicit entry: $out"
echo "$out" | grep -q "debian_test.iso" && ok "linux ISO attached" || bad "linux ISO not attached"
sum2=$(cksum "$TMP/cfg/labwc/rc.xml")
[ "$sum1" = "$sum2" ] && [ "$(grep -c '<windowRule ' "$TMP/cfg/labwc/rc.xml")" = 1 ] && ok "labwc rule is idempotent" || bad "labwc rc.xml changed on second run"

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
echo "-------------------------------------"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
