#!/usr/bin/env bash
# Publish a new release. Every change to the files should ship as a release.
# Usage: ./release.sh 0.2.0 [extra-notes-file]
# Does: bump VERSION, commit, tag, push, and create a detailed GitHub release.
set -euo pipefail
cd "$(dirname "$0")"

NEW_VERSION="${1:?usage: $0 <version> [extra-notes-file]}"
EXTRA_NOTES="${2:-}"

command -v gh >/dev/null || { echo "gh CLI required"; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Run: gh auth login"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "Working tree not clean - commit your changes first."; exit 1; }

LAST_TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
if [ -n "$LAST_TAG" ]; then
    RANGE="$LAST_TAG..HEAD"
else
    RANGE="HEAD"
fi

# bump the version string in the installer
sed -i "s/^VERSION=\"[^\"]*\"/VERSION=\"$NEW_VERSION\"/" install.sh

# log this release in the README "Updates" section (newest first)
SUMMARY="$(git log --pretty='%s' "$RANGE" | head -n1)"
if grep -q '^## Updates$' README.md; then
    awk -v line="- **v$NEW_VERSION** ($(date +%F)): $SUMMARY" '
        /^## Updates$/ { print; print ""; print line; skipblank = 1; next }
        skipblank && /^$/ { skipblank = 0; next }
        { skipblank = 0; print }
    ' README.md > README.md.tmp && mv README.md.tmp README.md
fi

git add -A

# build the per-platform archives so they match this version
if [ -x ./pack.sh ]; then
    ./pack.sh >/dev/null
fi

git commit -m "release v$NEW_VERSION" || true
git tag "v$NEW_VERSION"
git push origin main
git push origin "v$NEW_VERSION"

NOTES_FILE="$(mktemp)"
{
    echo "## hidden-vm v$NEW_VERSION"
    echo
    echo "A whole computer hidden inside a \`.mp4\` file."
    echo
    echo "### Changes since ${LAST_TAG:-the beginning}"
    echo
    git log --pretty='- %s (%h)' "$RANGE" | sed '$d'  # skip this release commit itself
    echo
    if [ -n "$EXTRA_NOTES" ] && [ -f "$EXTRA_NOTES" ]; then
        cat "$EXTRA_NOTES"
        echo
    fi
    cat <<'EOF'
### Downloads

| Platform | File | How to use |
|----------|------|------------|
| Linux    | `install.sh` (+ `extras/`) | `./install.sh` |
| macOS    | `extras/install-macos.sh` | `./extras/install-macos.sh` |
| Windows  | `extras/install-windows.ps1` | `powershell -ExecutionPolicy Bypass -File extras\install-windows.ps1` (needs WSL2) |

Or grab the whole source: **Code > Download ZIP**.

### What's in this release

- Encrypted container disguised as `holiday.mp4` (LUKS on Linux, encrypted APFS image on macOS)
- Menu installer: install / update / delete / unsupported mode
- Unsupported mode: Windows 11 hardware-check bypass (TPM, Secure Boot, RAM, CPU)
- VM launcher with UEFI firmware, virtio devices, monitor socket and serial log
EOF
} > "$NOTES_FILE"

gh release create "v$NEW_VERSION" --title "v$NEW_VERSION" --notes-file "$NOTES_FILE"
rm -f "$NOTES_FILE"

# upload the per-platform archives if they were built with ./pack.sh
if [ -d dist ] && [ -n "$(ls -A dist 2>/dev/null)" ]; then
    gh release upload "v$NEW_VERSION" dist/* --clobber
fi
echo "Released v$NEW_VERSION"
