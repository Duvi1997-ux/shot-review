# Lets Duvan's Mac sign in to this PC over SSH without a password (key only). Safe to run again.
$ErrorActionPreference = 'Stop'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host "Run this as administrator (double-click Add Mac SSH Key.cmd)." -ForegroundColor Red; Read-Host "Press Enter to close"; exit 1 }
$key = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIE7/ffH8pDZnvM5jgywBpFJLU5UD9l3SyPo3635gE884 duvans-macbook-pro'
try {
    # Administrators' keys live here on Windows OpenSSH, not in the user's .ssh folder.
    $file = "$env:ProgramData\ssh\administrators_authorized_keys"
    $lines = @(); if (Test-Path $file) { $lines = Get-Content $file }
    if ($lines -notcontains $key) { Add-Content -Path $file -Value $key -Encoding ascii }
    # Only SYSTEM and Administrators may read it, or sshd refuses to use it.
    icacls $file /inheritance:r /grant 'SYSTEM:F' /grant 'BUILTIN\Administrators:F' | Out-Null
    Restart-Service sshd
    Write-Host "DONE. The Mac can now run:  ssh $env:USERNAME@render-pc" -ForegroundColor Green
} catch { Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red }
Read-Host "Press Enter to close"
