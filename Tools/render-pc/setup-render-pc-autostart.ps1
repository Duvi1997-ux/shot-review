# Makes render-pc start Flamenco by itself and stay ready to render. Safe to run again.
#  1. Task "Flamenco Manager": starts at your Windows sign-in, as administrator (needed for Shaman symlinks), minimized.
#  2. Task "Flamenco Worker":  starts at your Windows sign-in, as you (so Blender uses your OptiX preferences), minimized.
#  3. Power: never sleep / hibernate / turn off disks while plugged in.
#  4. Windows Update: never restart by itself while you're signed in.
# Run in Terminal (Admin).
$ErrorActionPreference = 'Stop'
$dir  = 'D:\flamenco-3.9.3-windows-amd64'
$user = "$env:USERDOMAIN\$env:USERNAME"

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host "Run this in Terminal (Admin)." -ForegroundColor Red; Read-Host "Press Enter to close"; exit 1 }

try {
    foreach ($exe in 'flamenco-manager.exe', 'flamenco-worker.exe') {
        if (-not (Test-Path (Join-Path $dir $exe))) { throw "Can't find $dir\$exe" }
    }

    function Register-Flamenco($name, $exe, $runLevel, $delay) {
        $cmd = "Set-Location '$dir'; & '.\$exe'"
        $action    = New-ScheduledTaskAction -Execute 'powershell.exe' -WorkingDirectory $dir `
                       -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Minimized -Command `"$cmd`""
        $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $user
        $trigger.Delay = $delay
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel $runLevel
        $settings  = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries `
                       -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -StartWhenAvailable `
                       -RestartCount 10 -RestartInterval (New-TimeSpan -Minutes 1)
        Register-ScheduledTask -TaskName $name -Action $action -Trigger $trigger -Principal $principal `
            -Settings $settings -Force -ErrorAction Stop | Out-Null
        Write-Host "Task '$name' set to start at sign-in ($runLevel)"
    }
    Register-Flamenco 'Flamenco Manager' 'flamenco-manager.exe' 'Highest' 'PT10S'
    Register-Flamenco 'Flamenco Worker'  'flamenco-worker.exe'  'Limited' 'PT30S'

    powercfg /change standby-timeout-ac 0
    powercfg /change hibernate-timeout-ac 0
    powercfg /change disk-timeout-ac 0
    Write-Host "Power: never sleeps, hibernates or turns off disks while plugged in"

    $au = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'
    New-Item -Path $au -Force | Out-Null
    Set-ItemProperty -Path $au -Name NoAutoRebootWithLoggedOnUsers -Type DWord -Value 1
    Write-Host "Windows Update: no automatic restarts while you're signed in"

    # Swap the hand-started Flamenco windows for the new tasks.
    Get-Process flamenco-worker, flamenco-manager -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep 2
    Start-ScheduledTask -TaskName 'Flamenco Manager'
    Start-Sleep 8
    Start-ScheduledTask -TaskName 'Flamenco Worker'
    Start-Sleep 10

    $v = Invoke-RestMethod 'http://localhost:8080/api/v3/version' -TimeoutSec 10
    $w = (Invoke-RestMethod 'http://localhost:8080/api/v3/worker-mgt/workers' -TimeoutSec 10).workers
    Write-Host ""
    Write-Host "Manager $($v.version) running; workers: $(($w | ForEach-Object { "$($_.name) ($($_.status))" }) -join ', ')"
    Write-Host "DONE. Flamenco now starts by itself every time you sign in." -ForegroundColor Green
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
}
Read-Host "Press Enter to close"
