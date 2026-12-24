# hidden-vm one-shot Windows tuning - runs automatically at first login
# (from the tools CD) or manually:  D:\optimize-windows.cmd
# Idempotent: safe to run whenever.  -DisplayOnly just fixes the resolution
# (used by the automatic retry at the next logon after the driver loads).
param([switch]$DisplayOnly)
$ErrorActionPreference = 'Continue'
function Step($t) { Write-Host ""; Write-Host "== $t" -ForegroundColor Cyan }

if (-not $DisplayOnly) {
    Step "High-performance power plan"
    powercfg /setactive SCHEME_MIN

    Step "Disable SysMain (superfetch) and Windows Search indexing"
    foreach ($svc in 'SysMain', 'WSearch') {
        Set-Service $svc -StartupType Disabled -ErrorAction SilentlyContinue
        Stop-Service $svc -Force -ErrorAction SilentlyContinue
    }

    # Fast startup (hybrid shutdown) is unreliable inside QEMU: the saved
    # kernel state can come back with the USB keyboard/mouse dead after a
    # cold boot. A normal full shutdown/boot is only slightly slower.
    Step "Disable fast startup and remove the startup delay"
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' HiberbootEnabled 0 -ErrorAction SilentlyContinue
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
}

Step "Set the best available display resolution"
$displayOk = $false
try {
    if (-not ('HVDisplay' -as [type])) {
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
    [DllImport("user32.dll", CharSet = CharSet.Ansi)]
    public static extern bool EnumDisplaySettings(string dev, int mode, ref DEVMODE dm);
    [DllImport("user32.dll", CharSet = CharSet.Ansi)]
    public static extern int ChangeDisplaySettings(ref DEVMODE dm, int flags);

    public static DEVMODE NewMode() {
        DEVMODE dm = new DEVMODE();
        dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        return dm;
    }

    public static string Current() {
        DEVMODE dm = NewMode();
        if (!EnumDisplaySettings(null, -1, ref dm)) return "?";
        return dm.dmPelsWidth + "x" + dm.dmPelsHeight;
    }

    public static string ApplyBest() {
        DEVMODE dm = NewMode();
        int bestW = 0, bestH = 0, count = 0;
        for (int i = 0; EnumDisplaySettings(null, i, ref dm); i++) {
            count++;
            if (dm.dmBitsPerPel == 32 && (long)dm.dmPelsWidth * dm.dmPelsHeight > (long)bestW * bestH) {
                bestW = dm.dmPelsWidth; bestH = dm.dmPelsHeight;
            }
        }
        if (bestW == 0) return "FAIL: no 32-bit display modes found (" + count + " enumerated)";
        dm = NewMode();
        for (int i = 0; EnumDisplaySettings(null, i, ref dm); i++) {
            if (dm.dmPelsWidth == bestW && dm.dmPelsHeight == bestH && dm.dmBitsPerPel == 32) break;
        }
        dm.dmFields = 0x80000 | 0x100000;   // DM_PELSWIDTH | DM_PELSHEIGHT
        int r = ChangeDisplaySettings(ref dm, 1);   // CDS_UPDATEREGISTRY: survives reboots
        if (r == 0 || r == 1) return "OK " + bestW + "x" + bestH + " (" + count + " modes, code " + r + ")";
        return "FAIL: ChangeDisplaySettings(" + bestW + "x" + bestH + ") returned " + r + " (" + count + " modes)";
    }
}
'@
    }
    $gpu = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)
    $active = @($gpu | Where-Object { $_.Name -match 'VirtIO|Red Hat' })
    if ($active.Count -eq 0) {
        $names = ($gpu | ForEach-Object { $_.Name }) -join ', '
        Write-Host "VirtIO GPU driver is not active yet (display adapters: $names)."
    } else {
        Write-Host ("Before: {0}" -f [HVDisplay]::Current())
        $res = [HVDisplay]::ApplyBest()
        Write-Host ("Display: {0}" -f $res)
        Start-Sleep -Milliseconds 500
        $now = [HVDisplay]::Current()
        Write-Host ("After : {0}" -f $now)
        if (($res -match '^OK\s+(\d+)x(\d+)') -and ($now -eq ($Matches[1] + 'x' + $Matches[2]))) {
            $displayOk = $true
        }
    }
} catch {
    Write-Host "Resolution change failed: $_"
}

# If the GPU driver only becomes active after the install reboot (or the
# mode could not be set yet), run this script again at next logon. It is
# copied to the user profile first so the tools CD is not needed again.
$runOnce = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
if ($displayOk) {
    Remove-ItemProperty -Path $runOnce -Name 'HiddenVmDisplay' -ErrorAction SilentlyContinue
    Write-Host "Display resolution is set." -ForegroundColor Green
} else {
    try {
        $dir = Join-Path $env:LOCALAPPDATA 'hidden-vm'
        $copy = Join-Path $dir 'optimize-windows.ps1'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        if ($PSCommandPath -and ($PSCommandPath -ne $copy)) { Copy-Item -LiteralPath $PSCommandPath -Destination $copy -Force }
        if (-not (Test-Path $runOnce)) { New-Item -Path $runOnce -Force | Out-Null }
        $key = 'HKCU:\Software\hidden-vm'
        if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }
        $tries = 0
        $prev = Get-ItemProperty -Path $key -Name DisplayRetries -ErrorAction SilentlyContinue
        if ($prev) { $tries = [int]$prev.DisplayRetries }
        if ($tries -lt 5) {
            $cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$copy`" -DisplayOnly"
            Set-ItemProperty -Path $runOnce -Name 'HiddenVmDisplay' -Value $cmd
            Set-ItemProperty -Path $key -Name DisplayRetries -Value ($tries + 1)
            Write-Host "Display not ready - it will be set automatically at next logon (retry $($tries + 1)/5)." -ForegroundColor Yellow
        } else {
            Write-Host "Gave up on automatic display setup - set the resolution in Settings > Display." -ForegroundColor Yellow
        }
    } catch {
        Write-Host "Could not schedule the display retry: $_" -ForegroundColor Yellow
    }
}

Write-Host ""
if ($DisplayOnly) { Write-Host "Display step finished." } else { Write-Host "Done. A reboot applies everything." -ForegroundColor Green }
