# hidden-vm on Windows: run the installer inside WSL2.
# Usage (from the repo folder, in PowerShell):
#   powershell -ExecutionPolicy Bypass -File extras\install-windows.ps1
$ErrorActionPreference = "Stop"

Write-Host "==> Checking WSL2..." -ForegroundColor Cyan
$wsl = Get-Command wsl -ErrorAction SilentlyContinue
if (-not $wsl) {
    Write-Host "WSL is not installed. Run:  wsl --install Ubuntu" -ForegroundColor Yellow
    Write-Host "Then reboot and run this script again."
    exit 1
}

$distro = (wsl -l -q | Where-Object { $_ -match "Ubuntu" } | Select-Object -First 1)
if (-not $distro) {
    Write-Host "No Ubuntu WSL distro found. Run:  wsl --install Ubuntu" -ForegroundColor Yellow
    exit 1
}
Write-Host "==> Found WSL distro: $distro" -ForegroundColor Cyan

$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$wslRepo = (wsl wslpath -a "$repo").Trim()

Write-Host "==> Installing dependencies inside WSL (may ask for your Linux password)..."
wsl -d $distro -e bash -c "sudo apt-get update -qq && sudo apt-get install -y -qq cryptsetup-bin qemu-system qemu-utils curl e2fsprogs qemu-efi-aarch64 || true"

Write-Host "==> Starting the hidden-vm installer inside WSL..."
wsl -d $distro -e bash -c "cd '$wslRepo' && chmod +x install.sh && ./install.sh"

Write-Host ""
Write-Host "Done. Next time, open the menu from PowerShell with:" -ForegroundColor Green
Write-Host "  wsl -d $distro -e bash '$wslRepo/install.sh'"
