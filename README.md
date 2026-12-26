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

- Self-installing: the setup script checks for its requirements (QEMU, UEFI firmware, cryptsetup, ISO tools, ...) and installs anything missing with your package manager (apt-get, dnf/yum, pacman, zypper or Homebrew)
- Encrypted container named `*.mp4` (LUKS on Linux, encrypted disk image on macOS) - or **unencrypted** if you choose, still named `*.mp4`
- Passphrase handling: type your own, or type `rpp` and the PC generates a random passphrase for you (shown once)
- OS picker: Windows 11, or Linux (Debian / Ubuntu / Fedora / custom URL) with the ISO downloaded for you - or boot any local ISO file on your system and keep it saved for later
- Multi-OS vaults: sideload one or many OSes, each with its own disk, chosen from a boot menu
- Driver installer for Windows guests (`install-drivers.ps1`): all virtio drivers in one go
- Runs in a normal window by default (minimize it and use other apps while the VM keeps running); `FULLSCREEN=1` starts fullscreen instead, including on Wayland/labwc desktops
- One command on Linux: `sudo cryptsetup open vault` unlocks and mounts the container and starts the VM, with no separate mount or launcher step (you can still double-click the `.mp4` file or run the launcher by hand)
- Smooth display on Linux desktops with X11/XWayland: QEMU's window renders through OpenGL, which is noticeably smoother than the plain 2D display (~50-60 FPS instead of ~40 in our Pi 5 test); `GL=0` opts out
- Sizes the guest display to the host screen so there are no black bars
- Windows guests tune themselves on first login: drivers, best resolution (retried after the driver's first reboot), power plan, no animations - no manual steps
- Win11Debloat bundled for Windows guests (`debloat-windows.cmd`): strip the bloatware
- VM disk, configs and ISOs all live *inside* the container
- `install` / `update` / `delete` / `unsupported mode` menu - navigate with `a`/`d` (or arrow keys) and Enter
- Unsupported mode: bypass Windows 11 hardware checks (TPM, Secure Boot, RAM, CPU)
  so it can run on devices Microsoft says can't run Windows 11
- Works on Linux (native), macOS (Apple Silicon & Intel), Windows via WSL2

## Requirements

| Platform | What you need (installed automatically when missing) |
|----------|---------------|
| Linux    | `cryptsetup`, QEMU for your architecture (`qemu-system-*` plus the GUI display module), UEFI firmware (`qemu-efi-aarch64` on ARM, `ovmf` on x86), `qemu-utils` / `qemu-img`, `curl`, `e2fsprogs` (`mkfs.ext4`), `python3`, `unzip` and an ISO tool (`genisoimage` / `mkisofs`); on a graphical desktop `zenity` (or `kdialog`/`yad`) for the passphrase dialog when opening the `.mp4` |
| macOS    | [Homebrew](https://brew.sh) and `qemu` (the container itself uses built-in `hdiutil`) |
| Windows  | Windows 11 or 10 + WSL2 with Ubuntu — run `extras\install-windows.ps1` from PowerShell; the Linux dependencies are installed automatically inside WSL |

The installer checks all of these before installing or updating. If anything
is missing it installs the packages itself (your login password may be asked
for by `sudo` / Homebrew):

- Debian, Ubuntu, Raspberry Pi OS and WSL Ubuntu: `apt-get`
- Fedora / RHEL: `dnf` or `yum`
- Arch / Manjaro: `pacman`
- openSUSE: `zypper`
- macOS: Homebrew (installed first if `brew` itself is missing)

On Windows, `extras\install-windows.ps1` offers to install WSL + Ubuntu when
they are not set up yet. Run it from an Administrator PowerShell if WSL is
missing.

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

The script first checks the dependencies listed above and installs anything
missing. Pick **1) Install**, choose a container path (default
`~/holiday.mp4`), a size, and a passphrase. The installer then:

1. Creates the encrypted container
2. Mounts it at `~/vault`
3. Downloads the virtio driver ISO and prepares a launcher
4. Fetches or asks for your OS ISO, then just run `~/vault/launch-vm.sh`.
   On a brand-new (empty) disk the launcher notices this is a first install
   and attaches the helper CD so Windows Setup finds `autounattend.xml` and
   tunes itself at first login.

## Daily use

### One command: `sudo cryptsetup open vault`

The installer adds a small wrapper at `/usr/local/bin/cryptsetup` (ahead of
the real binary in sudo's `PATH`). It turns opening the configured container
as `vault` into a single command:

```bash
sudo cryptsetup open vault
```

It asks for your login password if `sudo` needs it, and for the LUKS
passphrase. Then it unlocks the container, mounts it at `~/vault` and starts
the VM in a window (detached, as your user, through the same handler as
double-clicking the file). Running it again while the vault is open just
starts the VM - no passphrase needed. The full form
`sudo cryptsetup open ~/holiday.mp4 vault` works the same way.

The wrapper only touches interactive opens of your container as `vault`.
Every other cryptsetup command (`close`, `status`, `isLuks`, ...), other
mappings and other containers pass straight through to the real binary.
Opens with `--key-file`/`-d` or `--test-passphrase` are never hooked (the
desktop handler and installer use those), and root scripts without
`SUDO_USER` keep stock behaviour. Source: `extras/cryptsetup-wrapper`.

### Double-click `holiday.mp4`

Opening `holiday.mp4` in a file manager (or `~/holiday.mp4` on the command
line) runs the installed handler:

1. Recognises the LUKS vault (it shows as "hidden-vm encrypted vault" rather than a video)
2. Asks for the vault passphrase, and for your computer login password if `sudo` needs it
3. Unlocks the LUKS container, mounts it at `~/vault` and starts the VM in a window
4. Next time you open the file while the vault is still mounted, no passwords are needed - the VM just starts

The vault stays mounted after the VM closes (until you lock it or reboot),
so opening the file or running `sudo cryptsetup open vault` again is instant.
Lock it when you want with:

```bash
sudo umount ~/vault && sudo cryptsetup close vault
```

The traditional manual route still works too (without the wrapper it is
what `sudo cryptsetup open vault` expands to):

```bash
# unlock and mount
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
snapshot from an idle desktop, not while something is installing, and during
a normal boot (`TOOLS=1`/`INSTALL=1` attach an extra CD which is left out
normally, so a snapshot taken with it would not match on the next launch;
`vmctl.sh save` therefore refuses while the helper CD is attached). A
snapshot also pins the VM's hardware configuration (vCPU count, RAM, devices),
so resume with the same settings; if you change them, delete the snapshot
(`vmctl.sh del`), cold boot once and save a new one. The OpenGL display
change below does not alter any device, so existing snapshots resume fine.

UEFI variables are volatile by default so the snapshot can save and restore
cleanly (the firmware finds Windows on the disk itself). Use `NOVARS=0` if
you specifically want NVRAM changes kept in `uefi_vars.fd` across cold boots.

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

## Windowed or fullscreen

The launcher starts the VM in a **window** by default, so you can minimize
it, move it or switch to other apps while Windows keeps running. The QEMU
menu bar is hidden (`show-menubar=off`) and `zoom-to-fit=on` scales the
guest inside the window.

Start fullscreen instead with `FULLSCREEN=1`:

```bash
FULLSCREEN=1 ~/vault/launch-vm.sh
```

On **labwc** (Raspberry Pi OS / Lubuntu Wayland, etc.) QEMU's own
`-full-screen` flag is ignored by the compositor. With `FULLSCREEN=1` the
launcher therefore adds a `windowRule` for QEMU to
`~/.config/labwc/rc.xml` (idempotent; the first change is backed up as
`rc.xml.bak`) and reloads labwc. In windowed mode (the default) it removes
that rule again if an older version installed it, so the VM really stays a
window. `Ctrl+Alt+F` toggles fullscreen while running too.

The launcher defaults to 2560M RAM and 3 vCPUs (`RAM=3G CPUS=2` overrides).

To size the guest display to the host screen the launcher passes the host
screen's current resolution to the GPU (`xrandr` or `wlr-randr`, with
`XRES=1600 YRES=900` as a manual override). Inside Windows the tuning
script picks that mode (the EDID preferred mode, normally 1600x900) and
keeps retrying automatically at the next logon if the GPU driver was not
active yet. Other OSes: pick the matching resolution in their display
settings.

### Smooth display with OpenGL

On Linux, when an X server is reachable (`DISPLAY` is set and its
`/tmp/.X11-unix/X<n>` socket exists - true on X11 and on XWayland, which
labwc and most Wayland desktops provide), the launcher runs QEMU's GTK
display with `gl=on` on **GDK's X11 backend** (`GDK_BACKEND=x11`). GTK's
native-Wayland GL path fails on some compositors, and the plain 2D display
without GL feels choppy.

- `GL=0 ~/vault/launch-vm.sh` forces the plain GTK display (no GL)
- `QEMU_DISPLAY=sdl ~/vault/launch-vm.sh` still picks SDL instead of GTK
- `DISPLAY` without an X socket (e.g. pure Wayland with no XWayland) falls
  back to the plain GTK display
- Windows throttles animations of a VM window that is completely covered by
  another window, so keep the QEMU window visible when judging smoothness

Measured on a Raspberry Pi 5 (4GB, 1600x900, 3 vCPU, 2560M RAM) with a WPF
`CompositionTarget.Rendering` probe in the Windows guest: the plain GTK
display averaged about 39-40 FPS; GDK's X11 backend with `gl=on` averaged
about 50-55 FPS and reached 60 FPS while its window is in the foreground.

## Auto-boot on mount (Linux)

If you'd rather not run the launcher by hand, install the systemd watcher:

```bash
./extras/setup-autoboot.sh
```

From then on, the VM starts by itself the moment the vault is mounted
(a systemd user service polls the mountpoint). It cooperates with the
double-click handler and the `sudo cryptsetup open vault` wrapper through a
lock, so only one VM starts. Disable it with
`systemctl --user disable --now vault-autoboot.service`.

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

## Windows helpers (install / drivers / tuning)

The launcher only attaches the helper CD (`windows-tools.iso`) when it is
useful:

- **First install**: automatic on a brand-new empty disk, or `INSTALL=1 ./launch-vm.sh`
  to boot an install ISO again later.
- **On demand**: `TOOLS=1 ./launch-vm.sh` attaches it during a normal boot, so
  `D:\` / `E:\` contains `optimize-windows.cmd` (tuning + resolution) and
  `install-drivers.ps1`.

On a normal boot the CD is detached, the OS disk has boot priority 0 and
CD-ROMs get higher boot indexes - so UEFI boots Windows directly (no
`BdsDxe: failed to load ... CD-ROM`) and snapshot resume never sees a
changed device list.

`optimize-windows.ps1` runs by itself at first login. It installs the
VirtIO drivers, disables fast startup (hybrid shutdown could bring Windows
back with dead USB input in QEMU), applies power/visual tuning and sets the
best display resolution. If the GPU driver only becomes active after the
first reboot, it copies itself to the user profile and schedules a one-time
`RunOnce` retry at the next logon. Run the local copy any time with
`%LOCALAPPDATA%\hidden-vm\optimize-windows.ps1`.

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

- **v0.16.0** (2026-12-25): smooth OpenGL display via GDK X11 + one-command 'sudo cryptsetup open vault'
- **v0.15.4** (2026-12-24): auto-install missing dependencies during install/update
- **v0.15.3** (2026-12-24): keep real videos in VLC; recognise plain-ext4 vaults
- **v0.15.2** (2026-12-24): open-file autoboot handler + windowed VM default
- **v0.15.1** (2026-12-24): fullscreen + snapshot polish: hide QEMU menu bar, snapshot-safe volatile UEFI vars by default, 2560M/3 vCPU defaults, EDID preferred display mode
- **v0.15.0** (2026-12-23): auto fullscreen (labwc rule) + host-sized display, first-boot helper CD only, Windows resolution retry and no fast startup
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
