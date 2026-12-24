# hidden-vm on Windows: run the installer inside WSL2.
# Usage (from the repo folder, in PowerShell):
#   powershell -ExecutionPolicy Bypass -File extras\install-windows.ps1
$ErrorActionPreference = "Stop"

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object -TypeName Security.Principal.WindowsPrincipal -ArgumentList $id
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

Write-Host "==> Checking WSL2..." -ForegroundColor Cyan
$wsl = Get-Command wsl -ErrorAction SilentlyContinue
if (-not $wsl) {
    Write-Host "WSL is not installed. Installing WSL + Ubuntu..." -ForegroundColor Yellow
    if (-not (Test-Admin)) {
        Write-Host "Run PowerShell as Administrator once:  wsl --install -d Ubuntu" -ForegroundColor Yellow
        Write-Host "Then reboot if asked and run this script again."
        exit 1
    }
    wsl --install -d Ubuntu
    Write-Host "WSL installed. Reboot Windows if asked, finish Ubuntu's first-run setup, then run this script again." -ForegroundColor Green
    exit 0
}

$distro = (wsl -l -q | Where-Object { $_ -match "Ubuntu" } | Select-Object -First 1)
if (-not $distro) {
    Write-Host "No Ubuntu WSL distro found. Installing Ubuntu..." -ForegroundColor Yellow
    wsl --install -d Ubuntu
    Write-Host "Ubuntu installed. Finish its first-run setup, then run this script again." -ForegroundColor Green
    exit 0
}
Write-Host "==> Found WSL distro: $distro" -ForegroundColor Cyan

$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$wslRepo = (wsl wslpath -a "$repo").Trim()

Write-Host "==> Starting the hidden-vm installer inside WSL..."
Write-Host "    Missing dependencies (cryptsetup, QEMU, UEFI firmware, ...) are installed automatically." -ForegroundColor Cyan
wsl -d $distro -e bash -c "cd '$wslRepo' && chmod +x install.sh && ./install.sh"

Write-Host ""
Write-Host "Done. Next time, open the menu from PowerShell with:" -ForegroundColor Green
Write-Host "  wsl -d $distro -e bash '$wslRepo/install.sh'"
