# hidden-vm one-shot Windows tuning - runs automatically at first login
# (from the tools CD) or manually:  D:\optimize-windows.cmd
# Idempotent: safe to run whenever.
$ErrorActionPreference = 'Continue'
function Step($t) { Write-Host ""; Write-Host "== $t" -ForegroundColor Cyan }

Step "High-performance power plan"
powercfg /setactive SCHEME_MIN

Step "Disable SysMain (superfetch) and Windows Search indexing"
foreach ($svc in 'SysMain', 'WSearch') {
    Set-Service $svc -StartupType Disabled -ErrorAction SilentlyContinue
    Stop-Service $svc -Force -ErrorAction SilentlyContinue
}

Step "Enable fast startup and remove the startup delay"
Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' HiberbootEnabled 1 -ErrorAction SilentlyContinue
New-Item 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Serialize' -Force | Out-Null
Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Serialize' StartupDelayInMSec 0

Step "Turn off animations and transparency (biggest 'feels laggy' factor)"
Set-ItemProperty 'HKCU:\Control Panel\Desktop' MinAnimate -Value 0
Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' VisualFXSetting 2 -ErrorAction SilentlyContinue
Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' EnableTransparency 0

Step "Installing virtio drivers from the driver CD"
$arch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'ARM64' } else { 'amd64' }
$root = $null
foreach ($l in (Get-PSDrive -PSProvider FileSystem).Name) {
    if (Test-Path "${l}:\NetKVM\w11\$arch") { $root = "${l}:\"; break }
}
if ($root) {
    Get-ChildItem -Path $root -Recurse -Filter *.inf -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match "\\w11\\$arch\\" } |
        ForEach-Object { pnputil /add-driver "$($_.FullName)" /install | Out-Null }
    Write-Host "drivers installed from $root"
} else {
    Write-Host "driver CD not attached - skipping drivers" -ForegroundColor Yellow
}

Step "Set the best available display resolution"
try {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public class HVDisplay {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
    public struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
        public int dmFields;
        public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
        public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency;
        public int dmICMMethod, dmICMIntent, dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
    }
    [DllImport("user32.dll")] public static extern bool EnumDisplaySettings(string dev, int mode, ref DEVMODE dm);
    [DllImport("user32.dll")] public static extern int ChangeDisplaySettings(ref DEVMODE dm, int flags);
}
'@
    $dm = New-Object HVDisplay+DEVMODE
    $dm.dmSize = [System.Runtime.InteropServices.Marshal]::SizeOf($dm)
    $bestW = 0; $bestH = 0
    $mode = 0
    while ([HVDisplay]::EnumDisplaySettings($null, $mode, [ref]$dm)) {
        if (($dm.dmBitsPerPel -eq 32) -and (($dm.dmPelsWidth * $dm.dmPelsHeight) -gt ($bestW * $bestH))) {
            $bestW = $dm.dmPelsWidth; $bestH = $dm.dmPelsHeight
        }
        $mode++
    }
    if ($bestW -gt 0) {
        $dm = New-Object HVDisplay+DEVMODE
        $dm.dmSize = [System.Runtime.InteropServices.Marshal]::SizeOf($dm)
        $mode = 0
        while ([HVDisplay]::EnumDisplaySettings($null, $mode, [ref]$dm)) {
            if ($dm.dmPelsWidth -eq $bestW -and $dm.dmPelsHeight -eq $bestH -and $dm.dmBitsPerPel -eq 32) { break }
            $mode++
        }
        $dm.dmFields = 0x80000 -bor 0x100000   # DM_PELSWIDTH | DM_PELSHEIGHT
        $r = [HVDisplay]::ChangeDisplaySettings([ref]$dm, 0)
        Write-Host "Requested ${bestW}x${bestH} (result code $r; 0 = success)"
        if ($r -ne 0) { Write-Host "Could not change it - do it manually in Settings > Display." -ForegroundColor Yellow }
    }
} catch {
    Write-Host "Resolution change failed: $_ - do it manually in Settings > Display." -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Done. A reboot applies everything." -ForegroundColor Green
