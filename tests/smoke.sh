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
mkdir -p "$TMP/vault" "$TMP/bin"
printf 'windows|disk-windows.qcow2|Win11_test.iso\nlinux|disk-linux.qcow2|debian_test.iso\n' > "$TMP/vault/vms.conf"
touch "$TMP/vault/Win11_test.iso" "$TMP/vault/debian_test.iso"
printf '#!/bin/sh\necho "STUB: $*"\n' > "$TMP/bin/qemu-system-aarch64"
chmod +x "$TMP/bin/qemu-system-aarch64"

msg()  { :; }
warn() { :; }
MOUNTPOINT="$TMP/vault"
eval "$(awk '/^write_launcher\(\)/{f=1} f && /multi-OS registry/{exit} f' "$REPO/install.sh")"
write_launcher >/dev/null 2>&1
if bash -n "$TMP/vault/launch-vm.sh"; then ok "generated launcher syntax"; else bad "generated launcher syntax"; fi

out=$(PATH="$TMP/bin:$PATH" "$TMP/vault/launch-vm.sh" </dev/null 2>&1)
echo "$out" | grep -q "Booting: windows" && ok "default entry = windows" || bad "default entry: $out"
echo "$out" | grep -q "Win11_test.iso" && ok "windows ISO attached" || bad "windows ISO not attached"

out=$(PATH="$TMP/bin:$PATH" "$TMP/vault/launch-vm.sh" linux </dev/null 2>&1)
echo "$out" | grep -q "Booting: linux" && ok "explicit entry = linux" || bad "explicit entry: $out"
echo "$out" | grep -q "debian_test.iso" && ok "linux ISO attached" || bad "linux ISO not attached"

out=$(PATH="$TMP/bin:$PATH" "$TMP/vault/launch-vm.sh" nope </dev/null 2>&1 || true)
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
