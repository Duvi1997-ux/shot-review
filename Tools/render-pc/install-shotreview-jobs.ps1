# Installs the two Shot Review job types into Flamenco on this PC. Safe to run again.
#  1. Copies shotreview_render.js and shotreview_cleanup.js (from this folder) into Flamenco's scripts folder.
#  2. If the scripts folder was new, restarts the Flamenco Manager so it notices the folder.
#  3. Checks that the Manager now lists both job types.
$ErrorActionPreference = 'Stop'
$dir     = 'D:\flamenco-3.9.3-windows-amd64'
$scripts = Join-Path $dir 'scripts'
$files   = 'shotreview_render.js', 'shotreview_cleanup.js'
$types   = 'shotreview-render', 'shotreview-cleanup'
$api     = 'http://localhost:8080/api/v3'

function Test-ManagerUp {
    try { Invoke-RestMethod "$api/version" -TimeoutSec 3 | Out-Null; return $true } catch { return $false }
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host "Run this as administrator." -ForegroundColor Red; Read-Host "Press Enter to close"; exit 1 }

try {
    if (-not (Test-Path (Join-Path $dir 'flamenco-manager.exe'))) { throw "Can't find $dir\flamenco-manager.exe" }
    foreach ($f in $files) {
        if (-not (Test-Path (Join-Path $PSScriptRoot $f))) { throw "Can't find $f next to this installer. Keep all the files together in one folder." }
    }

    $createdFolder = $false
    if (-not (Test-Path $scripts)) {
        New-Item -ItemType Directory -Path $scripts | Out-Null
        $createdFolder = $true
        Write-Host "Made the folder $scripts"
    }

    foreach ($f in $files) {
        Copy-Item (Join-Path $PSScriptRoot $f) (Join-Path $scripts $f) -Force
        Unblock-File (Join-Path $scripts $f)
        Write-Host "Copied $f"
    }

    if ($createdFolder) {
        # The Manager only looks for the scripts folder when it starts.
        if (Test-ManagerUp) {
            $jobs = (Invoke-RestMethod "$api/jobs" -TimeoutSec 10).jobs
            $busy = @($jobs | Where-Object { $_.status -eq 'active' })
            if ($busy.Count -gt 0) {
                Write-Host ""
                Write-Host "A render is running right now, so I did not restart Flamenco." -ForegroundColor Yellow
                Write-Host "The files are copied. Please run this installer again when the render has finished."
                Read-Host "Press Enter to close"
                exit 0
            }
        }
        Write-Host "Restarting the Flamenco Manager..."
        Stop-ScheduledTask -TaskName 'Flamenco Manager' -ErrorAction SilentlyContinue
        Start-Sleep 2
        Get-Process flamenco-manager -ErrorAction SilentlyContinue | Stop-Process -Force
        Start-Sleep 2
        Start-ScheduledTask -TaskName 'Flamenco Manager'
        $deadline = (Get-Date).AddSeconds(60)
        while (-not (Test-ManagerUp)) {
            if ((Get-Date) -gt $deadline) { throw "The Flamenco Manager did not come back within 60 seconds. Please sign out and in again, or start it by hand." }
            Start-Sleep 2
        }
        Write-Host "The Manager is back."
    }

    if (-not (Test-ManagerUp)) { throw "The Flamenco Manager is not running. Start it, then run this installer again." }
    $names = @((Invoke-RestMethod "$api/jobs/types" -TimeoutSec 10).job_types | ForEach-Object { $_.name })
    $missing = @($types | Where-Object { $names -notcontains $_ })
    Write-Host ""
    if ($missing.Count -eq 0) {
        Write-Host "Done. The render PC is ready for Shot Review." -ForegroundColor Green
    } else {
        Write-Host "FAILED: Flamenco does not list these job types yet: $($missing -join ', ')" -ForegroundColor Red
    }
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
}
Read-Host "Press Enter to close"
