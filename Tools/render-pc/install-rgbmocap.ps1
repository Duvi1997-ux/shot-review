# Installs RGB MoCap (github.com/toyxyz/toyxyz_RGBMocap) on render-pc. Safe to run again (it updates).
#  1. Installs Git for Windows if missing (winget).
#  2. Clones / updates the app into D:\RGBMoCap and runs its own installer (downloads Python runtimes,
#     Blender 4.5 runtime, FFmpeg, AI runtimes; several GB, can take 10-30 min). AI model weights are
#     downloaded later inside the app (Model Manager).
#  3. Installs the "RGB MoCap Bone Stream" add-on into this PC's Blender 5.3 and enables it.
#  4. Makes D:\Flamenco\renders\RGBMoCap for exports (shows up on the Mac as /Volumes/Renders/RGBMoCap)
#     and puts a "RGB MoCap" shortcut on the Desktop.
# Writes a log to D:\Flamenco\renders\RGBMoCap\install-log.txt. Run in Terminal (Admin).
$ErrorActionPreference = 'Stop'
$app      = 'D:\RGBMoCap'
$exports  = 'D:\Flamenco\renders\RGBMoCap'
$repo     = 'https://github.com/toyxyz/toyxyz_RGBMocap.git'
New-Item -ItemType Directory -Force -Path $exports | Out-Null
Start-Transcript -Path (Join-Path $exports 'install-log.txt') -Force | Out-Null
$ok = $false
try {
    Write-Host "== RGB MoCap install on $env:COMPUTERNAME, $(Get-Date)" -ForegroundColor Cyan

    # --- checks
    $free = [math]::Round((Get-PSDrive D).Free / 1GB)
    Write-Host "D: free space: $free GB"
    if ($free -lt 30) { throw "Only $free GB free on D:. Free up space (30 GB or more) and run again." }
    try { Write-Host "GPU: $((nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader) -join ', ')" } catch { Write-Host "nvidia-smi not found (GPU check skipped)" -ForegroundColor Yellow }
    $sac = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction SilentlyContinue).VerifiedAndReputablePolicyState
    if ($sac -eq 1) { Write-Host "WARNING: Smart App Control is ON. It can block RGB MoCap's private Python. If install or launch fails, turn it off in Windows Security > App & browser control." -ForegroundColor Yellow }
    else { Write-Host "Smart App Control: $(if ($sac -eq 2) {'evaluation'} elseif ($sac -eq 0) {'off'} else {'unknown'})" }

    # --- 1. Git
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Host "Installing Git for Windows..." -ForegroundColor Cyan
        winget install --id Git.Git -e --source winget --accept-package-agreements --accept-source-agreements --silent
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
        if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw "Git did not install. Install it from https://git-scm.com/download/win and run this again." }
    }
    Write-Host "Git: $(git --version)"

    # --- 2. Clone or update, then run the app's installer
    if (Test-Path (Join-Path $app '.git')) {
        Write-Host "Updating existing $app..." -ForegroundColor Cyan
        git -C $app pull --ff-only
    } else {
        Write-Host "Cloning into $app..." -ForegroundColor Cyan
        git clone $repo $app
    }
    Write-Host "Running RGB MoCap's installer (this is the long part)..." -ForegroundColor Cyan
    Set-Location $app
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $app 'tools\git_bootstrap.ps1')
    if ($LASTEXITCODE -ne 0) { throw "RGB MoCap's installer failed (exit $LASTEXITCODE). Scroll up for its message; running this script again retries." }
    Write-Host "RGB MoCap installer finished." -ForegroundColor Green

    # --- 3. Bone Stream add-on into Blender 5.3
    $blender = Get-ChildItem 'C:\Program Files\Blender Foundation' -Directory -Filter 'Blender 5.*' -ErrorAction SilentlyContinue |
               Sort-Object Name -Descending | ForEach-Object { Join-Path $_.FullName 'blender.exe' } | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $blender) { $blender = (Get-Command blender -ErrorAction SilentlyContinue).Source }
    if ($blender) {
        $ver = (& $blender --version | Select-Object -First 1) -replace 'Blender\s+(\d+\.\d+).*', '$1'
        $addons = Join-Path $env:APPDATA "Blender Foundation\Blender\$ver\scripts\addons"
        New-Item -ItemType Directory -Force -Path $addons | Out-Null
        $zip = Join-Path $app 'blender_addon\rgbmocap_bone_stream.zip'
        if (Test-Path (Join-Path $addons 'rgbmocap_bone_stream')) { Remove-Item -Recurse -Force (Join-Path $addons 'rgbmocap_bone_stream') }
        Expand-Archive -LiteralPath $zip -DestinationPath $addons -Force
        & $blender -b --python-expr "import bpy; bpy.ops.preferences.addon_enable(module='rgbmocap_bone_stream'); bpy.ops.wm.save_userpref(); print('ADDON_ENABLED', 'rgbmocap_bone_stream' in bpy.context.preferences.addons)" 2>&1 | Select-String 'ADDON_ENABLED|Error|Traceback'
        Write-Host "Bone Stream add-on installed into Blender $ver ($blender)." -ForegroundColor Green
    } else {
        Write-Host "Blender not found on this PC; add-on step skipped. Install it from blender.org and run this again." -ForegroundColor Yellow
    }

    # --- 4. Shortcut
    $ws = New-Object -ComObject WScript.Shell
    $sc = $ws.CreateShortcut((Join-Path ([Environment]::GetFolderPath('Desktop')) 'RGB MoCap.lnk'))
    $sc.TargetPath = Join-Path $app 'RGBMoCap.cmd'; $sc.WorkingDirectory = $app; $sc.Save()

    Write-Host ""
    Write-Host "DONE. Double-click 'RGB MoCap' on the Desktop to start it (keep its console open)." -ForegroundColor Green
    Write-Host "Export motion into $exports to see it on the Mac at /Volumes/Renders/RGBMoCap."
    Write-Host "INSTALL_OK"
    $ok = $true
}
catch { Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red }
finally { Stop-Transcript | Out-Null }
if (-not $ok) { Read-Host "Press Enter to close" }
