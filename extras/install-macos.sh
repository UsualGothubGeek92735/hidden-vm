#!/usr/bin/env bash
# hidden-vm on macOS: the installer checks requirements and installs anything
# missing (Homebrew itself and QEMU) before continuing.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
cd "$here"
chmod +x install.sh
exec ./install.sh "$@"
