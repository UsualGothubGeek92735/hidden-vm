# hidden-vm

**A whole computer hidden inside a `.mp4` file.**

`hidden-vm` creates an encrypted container disguised as a video file
(`holiday.mp4`), mounts it as a normal folder, and runs a virtual machine
inside it. Without your passphrase the file is just an encrypted blob that
nothing can boot from. With it, you get a full VM (Windows, Linux, or
whatever you install).

> The disguise is only the name. `file holiday.mp4` will honestly report
> "LUKS encrypted file" (Linux) or "encrypted disk image" (macOS). Nobody can
> open it without your passphrase, but don't expect it to fool `file`.

## Features

- Encrypted container named `*.mp4` (LUKS on Linux, encrypted disk image on macOS) - or **unencrypted** if you choose, still named `*.mp4`
- Passphrase handling: type your own, or type `rpp` and the PC generates a random passphrase for you (shown once)
- OS picker: Windows 11, or Linux (Debian / Ubuntu / Fedora / custom URL) with the ISO downloaded for you - or boot any local ISO file on your system and keep it saved for later
- Multi-OS vaults: sideload one or many OSes, each with its own disk, chosen from a boot menu
- Driver installer for Windows guests (`install-drivers.ps1`): all virtio drivers in one go
- Win11Debloat bundled for Windows guests (`debloat-windows.cmd`): strip the bloatware
- VM disk, configs and ISOs all live *inside* the container
- `install` / `update` / `delete` / `unsupported mode` menu - navigate with `a`/`d` (or arrow keys) and Enter
- Unsupported mode: bypass Windows 11 hardware checks (TPM, Secure Boot, RAM, CPU)
  so it can run on devices Microsoft says can't run Windows 11
- Works on Linux (native), macOS (Apple Silicon & Intel), Windows via WSL2

## Requirements

| Platform | What you need |
|----------|---------------|
| Linux    | `cryptsetup`, `qemu-system-*`, UEFI firmware (`qemu-efi-aarch64` / `ovmf`), `qemu-utils`, `curl` |
| macOS    | [Homebrew](https://brew.sh), then `brew install qemu` (container uses built-in `hdiutil`) |
| Windows  | Windows 11 or 10 + WSL2 (`wsl --install Ubuntu`) — the installer runs inside WSL |

Disk space: the container is sparse; a Windows VM needs ~35 GB real space
for a 40 GB container.

## Architecture support

The launcher adapts to the host architecture. QEMU can emulate almost
anything, but "supported" is not the same as "usable":

| Host arch | Guest | Notes |
|-----------|-------|-------|
| aarch64 / arm64 | arm64 | Native (KVM). Windows 11 Arm64, Linux distros |
| x86_64 / amd64 | x86_64 | Native (KVM). Windows 11, Linux distros |
| armv7l / armhf | 32-bit ARM | Best effort, Linux guests only |
| i686 / i386 | 32-bit x86 | Best effort, Linux guests only |
| riscv64, ppc64le, s390x, loongarch64 | matching | Best effort: Linux guests, limited graphics |

Windows guests only exist for x86_64 and ARM64 hosts. Cross-architecture
guests run under QEMU's software emulation (TCG) and are very slow.

## Quick start (Linux)

Download the archive for your platform from the
[latest release](https://github.com/UsualGothubGeek92735/hidden-vm/releases/latest)
(`hidden-vm-*-linux.tar.gz`, `-macos.tar.gz` or `-windows.zip`), or clone the repo:

```bash
git clone https://github.com/UsualGothubGeek92735/hidden-vm.git
cd hidden-vm
./install.sh
```

Pick **1) Install**, choose a container path (default `~/holiday.mp4`), a
size, and a passphrase. The installer then:

1. Creates the encrypted container
2. Mounts it at `~/vault`
3. Downloads the virtio driver ISO and prepares a launcher
4. Prints where to put your OS ISO (e.g. the Windows 11 Arm64 ISO from
   <https://www.microsoft.com/software-download/windows11arm64>)

## Daily use

```bash
# unlock
sudo cryptsetup open ~/holiday.mp4 vault && sudo mount /dev/mapper/vault ~/vault
# boot the VM
~/vault/launch-vm.sh
# lock again when done
sudo umount ~/vault && sudo cryptsetup close vault
```

On macOS the container is mounted with `hdiutil attach ~/holiday.mp4`.

## Instant boot (snapshot resume)

Instead of booting Windows every time, you can freeze the running VM into a
snapshot and resume from it in seconds:

```bash
# while the VM is running and idle at the desktop:
~/vault/vmctl.sh save          # snapshot named "quickboot"
~/vault/vmctl.sh list         # show snapshots
~/vault/vmctl.sh del          # delete it (then the next launch cold boots)

~/vault/launch-vm.sh          # resumes automatically if "quickboot" exists
RESUME=0 ~/vault/launch-vm.sh # force a normal cold boot once
```

Resume skips firmware, bootloader and Windows startup entirely. Caveats:
the clock jumps to the current time after resume, and you should save the
snapshot from an idle desktop, not while something is installing.

## Renaming the container

The `.mp4` name is part of the disguise. Change it any time with:

```bash
sudo custom_win              # asks for the new name
sudo custom_win vacation.mp4 # or directly
```

It renames the file, keeps the `.mp4` extension if you don't give one, and
updates the saved settings so all other commands use the new name. Refuses
to run while the vault is mounted. (Installed to `/usr/local/bin` by the
installer; the source is `extras/custom_win`.)

## Fullscreen

- While the VM window is open: press **Ctrl+Alt+F** (QEMU's shortcut, works any time)
- Or start it fullscreen: `FULLSCREEN=1 ./launch-vm.sh`

For a nicer fullscreen experience raise the resolution inside the guest
(Windows: right-click the desktop → Display settings).

## Auto-boot on mount (Linux)

If you'd rather not run the launcher by hand, install the systemd watcher:

```bash
./extras/setup-autoboot.sh
```

From then on, the VM starts by itself the moment the vault is mounted
(a systemd user path unit watches the mountpoint). Disable it with
`systemctl --user disable --now vault-autoboot.path`.

## Multiple OSes

Every install can sideload more than one OS. Each entry gets its own disk
(`disk-<name>.qcow2`) and ISO, tracked in `vms.conf` inside the vault:

```
windows|disk-windows.qcow2|Win11_Arm64_en-us.iso
linux|disk-linux.qcow2|debian-13.8.0-arm64-netinst.iso
```

The launcher is a small boot menu:

```bash
~/vault/launch-vm.sh            # menu (or first entry when non-interactive)
~/vault/launch-vm.sh linux      # boot a specific entry directly
```

## Drivers (Windows guests)

`install-drivers.ps1` is placed in the vault. Inside the Windows guest,
with the driver ISO attached, run it **as Administrator**:

```powershell
D:\install-drivers.ps1    # or wherever the vault ISO appears
```

It pnputil-installs every `w11\ARM64` (or `amd64`) virtio driver: display,
network, balloon, serial and friends. Keyboard, mouse and USB are inbox
drivers in Windows, nothing to install there.

For de-bloating, `debloat-windows.cmd` and a `Win11Debloat` folder are placed
in the vault whenever you add a Windows ISO. Run the `.cmd` as Administrator
inside Windows (there is no autorun - it's one double-click after install).

## One-shot Windows tuning (automatic)

When the tools CD is attached, `optimize-windows.ps1` runs **by itself at
first login** and tunes the fresh Windows:

- installs every virtio driver (display, network, balloon, ...)
- sets the best available display resolution
- disables SysMain / Search indexing, animations and transparency
- enables fast startup and the high-performance power plan

Re-run it any time from the CD: `D:\optimize-windows.cmd`

## Unsupported mode

Windows 11 refuses to install on many devices (no TPM 2.0, no Secure Boot,
less than 4 GB RAM, unsupported CPU). Turn on **unsupported mode** in the
installer and it places a `bypass.cmd` helper inside the vault. At the
"*This PC can't run Windows 11*" screen:

1. Press `Shift+F10` to open a command prompt
2. Run `D:\bypass.cmd` (or whatever drive letter the helper disk has)
3. Go back and retry the install

## Menu options

| Option | What it does |
|--------|--------------|
| 1) Install | Create container, mount, fetch drivers, write launcher |
| 2) Update | Pull the newest scripts from git and refresh the launcher (keeps your VM) |
| 3) Delete | Unmount, close and (optionally) shred the container |
| 4) Unsupported mode | Toggle the Windows 11 hardware-check bypass helper |
| 5) Quit | Exit |

## Updates

- **v0.14.0** (2026-12-23): one-shot Windows tuning: optimize-windows.ps1 auto-runs at first login (drivers, resolution, speed tweaks)
- **v0.13.0** (2026-12-22): instant boot: snapshot resume support in the launcher plus vmctl.sh helper
- **v0.12.1** (2026-12-22): display: zoom-to-fit so fullscreen scales instead of 1:1 with black bars
- **v0.12.0** (2026-12-22): add autounattend bypass medium, pack.sh per-platform archives, upload assets on release
- **v0.11.1** (2026-12-22): launcher: io_uring I/O backend and discard passthrough on Linux
- **v0.11.0** (2026-12-22): add custom_win helper: rename the .mp4 container (installed by the installer)
- **v0.10.0** (2026-12-22): architecture support: map all host arches (arm, i386, riscv64, ppc64le, s390x, loongarch64), per-arch machines, UEFI only where it exists, PCI-aware devices
- **v0.9.1** (2026-12-22): fullscreen support: -full-screen via FULLSCREEN=1 (Ctrl+Alt+F toggles live)
- **v0.9.0** (2026-12-22): add install-rustyfiles.ps1: install Rusty Files and replace Explorer as folder handler
- **v0.8.2** (2026-12-22): autoboot: replace inotify path unit with a reliable polling watcher (mount events never reach path units)
- **v0.8.1** (2026-12-22): add tests/smoke.sh: syntax, TUI navigation, boot menu and container checks
- **v0.8.0** (2026-12-21): keyboard-navigable menus (a/d or arrow keys, Enter to select)
- **v0.7.0** (2026-12-21): optional encryption (or keep the .mp4 unlocked), rpp random passphrase, Win11Debloat bundle for Windows guests
- **v0.6.1** (2026-12-21): README: tidy Updates section formatting
- **v0.6.0** (2026-12-21): README: add Updates section; release.sh logs every release there automatically

- **v0.5.0** (2026-12-21): custom ISO entries - boot any local ISO and keep it in `vms.conf` for later
- **v0.4.0** (2026-12-21): multi-OS vaults with boot menu, per-OS disks, Windows driver installer
- **v0.3.0** (2026-12-21): OS and distro picker with automatic ISO download (Debian/Ubuntu/Fedora/custom)
- **v0.2.0** (2026-12-21): auto-boot on vault mount (systemd path unit)
- **v0.1.0** (2026-12-21): first release - encrypted `.mp4` VM vault with menu installer

## Security notes

- There is no passphrase recovery. Lose it and the data is gone by design.
- The container protects data at rest. While it is unlocked and mounted,
  any process on the machine can read it.
- Keep backups of your VM disk (copy the container while it is closed).

## License

MIT
