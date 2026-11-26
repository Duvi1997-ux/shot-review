# Installs the two Shot Review job types into Flamenco on this PC. Safe to run as often as you like.
#  1. Copies shotreview_render.js and shotreview_cleanup.js (from this folder) into Flamenco's scripts folder.
#  2. If the Flamenco Manager does not list both job types yet, restarts it (never while a render is running).
#  3. Checks that the Manager lists both job types.
$ErrorActionPreference = 'Stop'
$dir     = 'D:\flamenco-3.9.3-windows-amd64'
$scripts = Join-Path $dir 'scripts'
$files   = 'shotreview_render.js', 'shotreview_cleanup.js'
$types   = 'shotreview-render', 'shotreview-cleanup'
$api     = 'http://localhost:8080/api/v3'

# Returns the job type names the Manager lists, or $null when the Manager does not answer.
function Get-JobTypeNames {
    try {
        $r = Invoke-RestMethod "$api/jobs/types" -TimeoutSec 5
        return @($r.job_types | ForEach-Object { $_.name })
    } catch {
        return $null
    }
}

function Get-MissingTypes {
    $names = Get-JobTypeNames
    if ($null -eq $names) { return $types }
    return @($types | Where-Object { $names -notcontains $_ })
}

function Test-ManagerUp {
    try { Invoke-RestMethod "$api/version" -TimeoutSec 3 | Out-Null; return $true } catch { return $false }
}

try {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { throw "Run this as administrator (double-click 'Install Shot Review Jobs.cmd')." }

    if (-not (Test-Path (Join-Path $dir 'flamenco-manager.exe'))) { throw "Can't find $dir\flamenco-manager.exe" }
    foreach ($f in $files) {
        if (-not (Test-Path (Join-Path $PSScriptRoot $f))) { throw "Can't find $f next to this installer. Keep all the files together in one folder." }
    }

    if (-not (Test-Path $scripts)) {
        New-Item -ItemType Directory -Path $scripts | Out-Null
        Write-Host "Made the folder $scripts"
    }
    foreach ($f in $files) {
        Copy-Item (Join-Path $PSScriptRoot $f) (Join-Path $scripts $f) -Force
        Unblock-File (Join-Path $scripts $f)
        Write-Host "Copied $f"
    }

    $missing = @(Get-MissingTypes)
    if ($missing.Count -eq 0) {
        Write-Host ""
        Write-Host "Done. The render PC is ready for Shot Review." -ForegroundColor Green
    } else {
        $canRestart = $true
        if (Test-ManagerUp) {
            $jobs = (Invoke-RestMethod "$api/jobs" -TimeoutSec 10).jobs
            $busy = @($jobs | Where-Object { $_.status -eq 'active' })
            if ($busy.Count -gt 0) { $canRestart = $false }
        }
        if (-not $canRestart) {
            Write-Host ""
            Write-Host "A render is running right now, so I did not restart Flamenco." -ForegroundColor Yellow
            Write-Host "The files are already copied. Double-click this installer again when the render has finished."
        } else {
            if (-not (Get-ScheduledTask -TaskName 'Flamenco Manager' -ErrorAction SilentlyContinue)) {
                throw "Can't find the 'Flamenco Manager' start-up task. The files are copied; restart Flamenco Manager by hand, then double-click this file again."
            }
            Write-Host "Restarting the Flamenco Manager..."
            Stop-ScheduledTask -TaskName 'Flamenco Manager' -ErrorAction SilentlyContinue
            Start-Sleep 2
            Get-Process flamenco-manager -ErrorAction SilentlyContinue | Stop-Process -Force
            Start-Sleep 2
            Start-ScheduledTask -TaskName 'Flamenco Manager'
            $deadline = (Get-Date).AddSeconds(60)
            while (-not (Test-ManagerUp)) {
                if ((Get-Date) -gt $deadline) { throw "The Flamenco Manager did not answer within 60 seconds. Sign out and in again, or start it by hand, then run this installer again." }
                Start-Sleep 2
            }
            Write-Host "The Manager is back."
            $missing = @(Get-MissingTypes)
            Write-Host ""
            if ($missing.Count -eq 0) {
                Write-Host "Done. The render PC is ready for Shot Review." -ForegroundColor Green
            } else {
                Write-Host "FAILED: Flamenco does not list these job types: $($missing -join ', ')" -ForegroundColor Red
            }
        }
    }
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    Read-Host "Press Enter to close"
}
