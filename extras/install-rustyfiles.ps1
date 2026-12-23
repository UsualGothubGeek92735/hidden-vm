# Install Rusty Files (open-source Rust file manager) in a Windows guest
# and let it take over from File Explorer.
# Run as Administrator. Official repo: https://github.com/gelenmedya/rustyfiles
$ErrorActionPreference = 'Stop'

$arm = ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64')
$assetName = if ($arm) { 'rustyfiles-win-arm64-Setup.exe' } else { 'rustyfiles-win-Setup.exe' }

Write-Host "Fetching the latest rustyfiles release info..."
$rel = Invoke-RestMethod 'https://api.github.com/repos/gelenmedya/rustyfiles/releases/latest'
$asset = $rel.assets | Where-Object { $_.name -eq $assetName } | Select-Object -First 1
if (-not $asset) {
    Write-Host "No '$assetName' asset in release $($rel.tag_name). Check https://github.com/gelenmedya/rustyfiles/releases"
    exit 1
}

$out = Join-Path $env:TEMP $assetName
Write-Host "Downloading $assetName ($($rel.tag_name))..."
Invoke-WebRequest $asset.browser_download_url -OutFile $out

Write-Host "Running the installer (it may take a while on slow VMs)..."
Start-Process $out -Wait

Write-Host ""
Write-Host "Done. On first launch, rustyfiles asks:"
Write-Host '  "Open folders in rustyfiles?"  ->  choose Yes to replace File Explorer'
Write-Host "  (Win+E, desktop folders and 'Show in folder' will then open in rustyfiles)"
Write-Host "You can change it later in rustyfiles Settings."
