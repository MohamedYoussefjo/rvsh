
param(
    [Parameter(Mandatory = $true)]
    [string]$PublicKeyPath,

    [int]$ApiPort = 8697
)

$ErrorActionPreference = "Stop"

function Step($Message) {
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Assert-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)

    if (-not $principal.IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )) {
        throw "Lance PowerShell en tant qu'administrateur."
    }
}

Assert-Admin

# 1. Verify VMware Workstation
Step "Verification de VMware Workstation"

$Vmrest = Join-Path $env:ProgramFiles `
    "VMware\VMware Workstation\vmrest.exe"

if (-not (Test-Path $Vmrest)) {
    throw "vmrest.exe introuvable : $Vmrest"
}

Write-Host "VMware REST API executable : $Vmrest"

# 2. Verify public key
Step "Configuration de la cle SSH RVSH"

if (-not (Test-Path $PublicKeyPath)) {
    throw "Cle publique introuvable : $PublicKeyPath"
}

$PublicKey = (Get-Content $PublicKeyPath -Raw).Trim()

if ($PublicKey -notmatch '^ssh-ed25519\s+\S+') {
    throw "Format de cle publique Ed25519 invalide."
}

$AuthorizedKeys = Join-Path $env:ProgramData `
    "ssh\administrators_authorized_keys"

$SshDirectory = Join-Path $env:ProgramData "ssh"

if (-not (Test-Path $SshDirectory)) {
    New-Item -ItemType Directory -Path $SshDirectory -Force | Out-Null
}

if (-not (Test-Path $AuthorizedKeys)) {
    New-Item -ItemType File -Path $AuthorizedKeys -Force | Out-Null
}

$ExistingKeys = @(Get-Content $AuthorizedKeys -ErrorAction SilentlyContinue)

if ($ExistingKeys -notcontains $PublicKey) {
    Add-Content -Path $AuthorizedKeys -Value $PublicKey -Encoding ascii
    Write-Host "Cle publique ajoutee."
}
else {
    Write-Host "Cle publique deja presente."
}

# Protect administrators_authorized_keys
icacls.exe $AuthorizedKeys /inheritance:r | Out-Null
icacls.exe $AuthorizedKeys /grant:r `
    "*S-1-5-18:(F)" `
    "*S-1-5-32-544:(F)" | Out-Null

# 3. Configure OpenSSH
Step "Configuration OpenSSH Server"

$Sshd = Join-Path $env:WINDIR "System32\OpenSSH\sshd.exe"

if (-not (Test-Path $Sshd)) {
    throw "OpenSSH Server introuvable. Installe OpenSSH Server avant de continuer."
}

Set-Service -Name sshd -StartupType Automatic
Start-Service -Name sshd

$SshdConfig = Join-Path $SshDirectory "sshd_config"

if (-not (Test-Path $SshdConfig)) {
    throw "Fichier sshd_config introuvable."
}

$ConfigContent = Get-Content $SshdConfig -Raw

if ($ConfigContent -notmatch '(?m)^\s*Match Group administrators\s*$') {
    Add-Content -Path $SshdConfig -Value @"

# RVSH - Administrators use the shared authorized keys file
Match Group administrators
    AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys
"@
}

& $Sshd -t
if ($LASTEXITCODE -ne 0) {
    throw "Configuration SSH invalide. Verifie sshd_config."
}

Restart-Service sshd

# 4. Configure firewall
Step "Regle pare-feu SSH"

$Rule = Get-NetFirewallRule -Name "RVSH-OpenSSH" `
    -ErrorAction SilentlyContinue

if (-not $Rule) {
    New-NetFirewallRule `
        -Name "RVSH-OpenSSH" `
        -DisplayName "RVSH OpenSSH Server" `
        -Enabled True `
        -Direction Inbound `
        -Protocol TCP `
        -LocalPort 22 `
        -Action Allow `
        -Profile Private | Out-Null
}

# 5. Configure VMware REST API scheduled task
Step "Configuration du demarrage automatique VMware API"

$TaskName = "RVSH VMware REST API"
$CurrentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name

$Action = New-ScheduledTaskAction `
    -Execute $Vmrest `
    -Argument "-p $ApiPort"

$Trigger = New-ScheduledTaskTrigger -AtLogOn -User $CurrentUser

$Principal = New-ScheduledTaskPrincipal `
    -UserId $CurrentUser `
    -LogonType Interactive `
    -RunLevel Highest

$Settings = New-ScheduledTaskSettingsSet `
    -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Seconds 0)

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $Action `
    -Trigger $Trigger `
    -Principal $Principal `
    -Settings $Settings `
    -Force | Out-Null

# Start API if not already listening
$Listening = Get-NetTCPConnection `
    -LocalPort $ApiPort `
    -State Listen `
    -ErrorAction SilentlyContinue

if (-not $Listening) {
    Start-ScheduledTask -TaskName $TaskName
    Start-Sleep -Seconds 3
}

$Listening = Get-NetTCPConnection `
    -LocalPort $ApiPort `
    -State Listen `
    -ErrorAction SilentlyContinue

if (-not $Listening) {
    throw "VMware API ne semble pas ecouter sur le port $ApiPort."
}

Write-Host "`n[OK] Configuration Windows RVSH terminee." -ForegroundColor Green
Write-Host "SSH : port 22"
Write-Host "VMware REST API : port $ApiPort (localhost)"
Write-Host "Tache planifiee : $TaskName"
