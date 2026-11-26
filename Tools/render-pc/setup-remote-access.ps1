# Turns on Remote Desktop and SSH on the render PC so Duvan's Mac can control it from the office or from home.
# Both are allowed only from Tailscale (100.64.0.0/10), never from the internet. Safe to run again.
$ErrorActionPreference = 'Stop'
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Write-Host "Run this as administrator (double-click Setup Remote Access.cmd, or Terminal (Admin))." -ForegroundColor Red; Read-Host "Press Enter to close"; exit 1 }
$ts = '100.64.0.0/10'
try {
    # --- Remote Desktop (screen control from the Mac's "Windows App") ---
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name 'fDenyTSConnections' -Value 0
    Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name 'UserAuthentication' -Value 1
    Set-Service -Name TermService -StartupType Automatic
    Start-Service -Name TermService -ErrorAction SilentlyContinue
    # Windows' own Remote Desktop rules open 3389 to everyone; keep them off and use our Tailscale-only rule.
    Get-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue | Disable-NetFirewallRule
    $rule = 'Remote Desktop from Tailscale'
    if (-not (Get-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName $rule -Direction Inbound -Protocol TCP -LocalPort 3389 `
            -RemoteAddress $ts -Action Allow -Profile Any | Out-Null
    }
    Write-Host "Remote Desktop: on, allowed from Tailscale only"

    # --- SSH (lets Claude run setup and clean-up on this PC from the Mac) ---
    $cap = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
    if ($cap.State -ne 'Installed') {
        Write-Host "Installing the OpenSSH Server feature (a minute)..."
        Add-WindowsCapability -Online -Name $cap.Name | Out-Null
    }
    Set-Service -Name sshd -StartupType Automatic
    Start-Service -Name sshd
    # PowerShell as the shell for SSH sessions, so one-line commands from the Mac work the same as in Terminal.
    New-Item -Path 'HKLM:\SOFTWARE\OpenSSH' -Force | Out-Null
    Set-ItemProperty -Path 'HKLM:\SOFTWARE\OpenSSH' -Name 'DefaultShell' `
        -Value "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    # The feature adds a rule open to everyone; replace it with a Tailscale-only one.
    Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Disable-NetFirewallRule
    $rule = 'SSH from Tailscale'
    if (-not (Get-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -DisplayName $rule -Direction Inbound -Protocol TCP -LocalPort 22 `
            -RemoteAddress $ts -Action Allow -Profile Any | Out-Null
    }
    Write-Host "SSH: on, allowed from Tailscale only"

    Write-Host ""
    Write-Host "DONE." -ForegroundColor Green
    Write-Host "Mac screen control: install Microsoft's 'Windows App' and add  render-pc  with this Windows account"
    Write-Host "  ($env:USERNAME or your Microsoft email) and its password (not the PIN)."
    Write-Host "Mac terminal / Claude:  ssh $env:USERNAME@render-pc"
} catch {
    Write-Host "FAILED: $($_.Exception.Message)" -ForegroundColor Red
}
Read-Host "Press Enter to close"
