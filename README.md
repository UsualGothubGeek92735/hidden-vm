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

- Encrypted container named `*.mp4` (LUKS on Linux, encrypted disk image on macOS)
- OS picker: Windows 11, or Linux (Debian / Ubuntu / Fedora / custom URL) with the ISO downloaded for you
- VM disk, configs and ISOs all live *inside* the container
- `install` / `update` / `delete` / `unsupported mode` menu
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

## Quick start (Linux)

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

## Auto-boot on mount (Linux)

If you'd rather not run the launcher by hand, install the systemd watcher:

```bash
./extras/setup-autoboot.sh
```

From then on, the VM starts by itself the moment the vault is mounted
(a systemd user path unit watches the mountpoint). Disable it with
`systemctl --user disable --now vault-autoboot.path`.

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

## Security notes

- There is no passphrase recovery. Lose it and the data is gone by design.
- The container protects data at rest. While it is unlocked and mounted,
  any process on the machine can read it.
- Keep backups of your VM disk (copy the container while it is closed).

## License

MIT
