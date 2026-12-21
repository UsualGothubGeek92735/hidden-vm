#!/usr/bin/env bash
# hidden-vm on macOS: install dependencies with Homebrew, then run the installer.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"

if ! command -v brew >/dev/null; then
    echo "Homebrew is required: https://brew.sh"
    exit 1
fi

echo "==> Installing QEMU with Homebrew (if needed)"
brew list qemu >/dev/null 2>&1 || brew install qemu

echo "==> Starting hidden-vm"
cd "$here"
chmod +x install.sh
./install.sh
