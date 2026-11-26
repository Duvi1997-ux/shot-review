# Shares D:\Flamenco\renders as \\render-pc\Renders (read-only) for Duvan's Mac,
# reachable only over Tailscale (100.64.0.0/10). Safe to run again.
$ErrorActionPreference = 'Stop'
$path  = 'D:\Flamenco\renders'
$share = 'Renders'
$user  = "$env:COMPUTERNAME\$env:USERNAME"
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host "Run this as administrator (double-click Setup Renders Share.cmd, or Terminal (Admin))." -ForegroundColor Red; Read-Host "Press Enter to close"; exit 1 }
try {
    New-Item -ItemType Directory -Force -Path $path | Out-Null
    if (-not (Get-SmbShare -Name $share -ErrorAction SilentlyContinue)) {
        New-SmbShare -Name $share -Path $path -ReadAccess $user -ErrorAction Stop | Out-Null
        Write-Host "Created share \\$env:COMPUTERNAME\$share -> $path (read-only for $user)"
    } else {
        Write-Host "Share \\$env:COMPUTERNAME\$share already exists"
    }
    $rule = 'SMB from Tailscale (Flamenco renders)'
    if (-not (Get-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName $rule -Direction Inbound -Protocol TCP -LocalPort 445 `
            -RemoteAddress 100.64.0.0/10 -Action Allow -Profile Any -ErrorAction Stop | Out-Null
        Write-Host "Firewall: file sharing allowed from Tailscale only"
    }
    Write-Host ""
    Write-Host "DONE. On the Mac, log in as: $env:USERNAME (or your Microsoft account email)" -ForegroundColor Green
    Write-Host "with this Windows account's password (not the PIN)."
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
}
Read-Host "Press Enter to close"
