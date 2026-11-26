# Installs the two Shot Review job types into Flamenco on this PC. Safe to run as often as you like.
#  1. Copies shotreview_render.js and shotreview_cleanup.js (from this folder) into Flamenco's scripts folder.
#     Files sent again with Taildrop land beside the old ones as "name (1).js": the newest copy of each is used.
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

# The most recently changed file in this folder whose name starts like $name (shotreview_render.js,
# shotreview_render (1).js, ...), or $null.
function Get-NewestCopy([string]$name) {
    $stem = [IO.Path]::GetFileNameWithoutExtension($name)
    $ext  = [IO.Path]::GetExtension($name)
    return Get-ChildItem -LiteralPath $PSScriptRoot -File |
        Where-Object { $_.Name.StartsWith($stem, [StringComparison]::OrdinalIgnoreCase) -and $_.Extension -eq $ext } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
}

function Test-ManagerUp {
    try { Invoke-RestMethod "$api/version" -TimeoutSec 3 | Out-Null; return $true } catch { return $false }
}

try {
    $isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) { throw "This needs administrator rights. Double-click 'Install Shot Review Jobs.cmd' and click Yes when Windows asks for permission." }

    if (-not (Test-Path (Join-Path $dir 'flamenco-manager.exe'))) { throw "Can't find $dir\flamenco-manager.exe. Flamenco 3.9.3 must be in that folder." }
    $sources = @{}
    foreach ($f in $files) {
        $newest = Get-NewestCopy $f
        if ($null -eq $newest) { throw "Can't find $f next to this installer. Keep all the files together in one folder." }
        $sources[$f] = $newest.FullName
    }

    if (-not (Test-Path $scripts)) {
        New-Item -ItemType Directory -Path $scripts | Out-Null
        Write-Host "Made the folder $scripts"
    }
    foreach ($f in $files) {
        Copy-Item -LiteralPath $sources[$f] -Destination (Join-Path $scripts $f) -Force
        Unblock-File (Join-Path $scripts $f)
        $from = Split-Path $sources[$f] -Leaf
        if ($from -eq $f) { Write-Host "Copied $f" } else { Write-Host "Copied $from as $f (the newest copy)" }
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
            Write-Host "A render is running right now, so I did not restart Flamenco Manager." -ForegroundColor Yellow
            Write-Host "Shot Review can't use the render PC until Flamenco Manager restarts." -ForegroundColor Yellow
            Write-Host "The files are already copied. Double-click this installer again when the render has finished." -ForegroundColor Yellow
        } else {
            if (-not (Get-ScheduledTask -TaskName 'Flamenco Manager' -ErrorAction SilentlyContinue)) {
                throw "Can't find the 'Flamenco Manager' start-up task. The files are copied: restart Flamenco Manager by hand, then double-click this installer again."
            }
            Write-Host "Restarting Flamenco Manager..."
            Stop-ScheduledTask -TaskName 'Flamenco Manager' -ErrorAction SilentlyContinue
            Start-Sleep 2
            Get-Process flamenco-manager -ErrorAction SilentlyContinue | Stop-Process -Force
            Start-Sleep 2
            Start-ScheduledTask -TaskName 'Flamenco Manager'
            $deadline = (Get-Date).AddSeconds(60)
            while (-not (Test-ManagerUp)) {
                if ((Get-Date) -gt $deadline) { throw "Flamenco Manager did not answer within 60 seconds. Sign out and in again, or start it by hand, then double-click this installer again." }
                Start-Sleep 2
            }
            Write-Host "Flamenco Manager is back."
            $missing = @(Get-MissingTypes)
            Write-Host ""
            if ($missing.Count -eq 0) {
                Write-Host "Done. The render PC is ready for Shot Review." -ForegroundColor Green
            } else {
                Write-Host "FAILED: Flamenco Manager does not list these job types: $($missing -join ', ')." -ForegroundColor Red
                Write-Host "Restart the render PC, then double-click this installer again. If it still fails, look in Flamenco Manager's log for the job type's name." -ForegroundColor Red
            }
        }
    }
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
} finally {
    Read-Host "Press Enter to close"
}
