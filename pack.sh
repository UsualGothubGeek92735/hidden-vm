#!/usr/bin/env bash
# Build downloadable archives for Linux, macOS and Windows into dist/.
# The release script uploads them as GitHub release assets.
set -euo pipefail
cd "$(dirname "$0")"

VERSION=$(sed -n 's/^VERSION="\(.*\)"/\1/p' install.sh)
DIST=dist
BUILD=build
rm -rf "$DIST" "$BUILD"
mkdir -p "$DIST" "$BUILD"

stage() {  # platform
    local p="$1" d="$BUILD/$1"
    mkdir -p "$d/extras"
    cp install.sh README.md LICENSE "$d"/
    cp extras/bypass.cmd extras/autounattend.xml "$d/extras/"
    case "$p" in
        linux)
            cp extras/install-macos.sh extras/setup-autoboot.sh extras/custom_win \
               extras/hidden-vm-open extras/hidden-vm.xml extras/cryptsetup-wrapper "$d/extras/"
            chmod +x "$d/install.sh" "$d/extras/"*.sh "$d/extras/custom_win" "$d/extras/hidden-vm-open" "$d/extras/cryptsetup-wrapper" ;;
        macos)
            cp extras/install-macos.sh "$d/extras/"
            chmod +x "$d/install.sh" "$d/extras/install-macos.sh" ;;
        windows)
            cp extras/install-windows.ps1 "$d/extras/"
            cat > "$d/run.cmd" <<'EOF'
@echo off
rem hidden-vm for Windows - runs the installer inside WSL2
powershell -ExecutionPolicy Bypass -File "%~dp0extras\install-windows.ps1"
pause
EOF
            chmod +x "$d/install.sh" ;;
    esac
}

stage linux
stage macos
stage windows

tar -C "$BUILD/linux"   -czf "$DIST/hidden-vm-$VERSION-linux.tar.gz"   .
tar -C "$BUILD/macos"   -czf "$DIST/hidden-vm-$VERSION-macos.tar.gz"   .
(cd "$BUILD/windows" && zip -qr "../../$DIST/hidden-vm-$VERSION-windows.zip" .)

rm -rf "$BUILD"
echo "Built:"
ls -lh "$DIST"
