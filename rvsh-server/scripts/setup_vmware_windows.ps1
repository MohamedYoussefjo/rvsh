
param(
    [string]$PublicKeyPath = "",
    [int]$ApiPort = 8697
)

$ErrorActionPreference = "Stop"

function Step {
    param([string]$Message)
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

try {
    Assert-Admin

    # 1. VMware Workstation
    Step "Verification de VMware Workstation"

    $Vmrest = Join-Path $env:ProgramFiles `
        "VMware\VMware Workstation\vmrest.exe"

    if (-not (Test-Path $Vmrest)) {
        throw "vmrest.exe introuvable : $Vmrest"
    }

    Write-Host "VMware REST API : $Vmrest" -ForegroundColor Green

    # 2. SSH public key
    Step "Configuration de la cle SSH RVSH"

    if ([string]::IsNullOrWhiteSpace($PublicKeyPath)) {
        Write-Host "Colle la cle publique generee sur Kali."
        $PublicKey = Read-Host "Cle publique SSH"
    }
    else {
        if (-not (Test-Path $PublicKeyPath)) {
            throw "Cle publique introuvable : $PublicKeyPath"
        }

        $PublicKey = (Get-Content $PublicKeyPath -Raw).Trim()
    }

    if ($PublicKey -notmatch '^ssh-ed25519\s+\S+') {
        throw "Format de cle publique Ed25519 invalide."
    }

    $SshDirectory = Join-Path $env:ProgramData "ssh"

    $AuthorizedKeys = Join-Path $SshDirectory `
        "administrators_authorized_keys"

    New-Item -ItemType Directory `
        -Path $SshDirectory -Force | Out-Null

    if (-not (Test-Path $AuthorizedKeys)) {
        New-Item -ItemType File `
            -Path $AuthorizedKeys -Force | Out-Null
    }

    $ExistingKeys = @(
        Get-Content $AuthorizedKeys -ErrorAction SilentlyContinue
    )

    if ($ExistingKeys -notcontains $PublicKey) {
        Add-Content -Path $AuthorizedKeys `
            -Value $PublicKey -Encoding ascii

        Write-Host "Cle publique ajoutee."
    }
    else {
        Write-Host "Cle publique deja presente."
    }

    # Protect authorized keys
    icacls.exe $AuthorizedKeys /inheritance:r | Out-Null

    icacls.exe $AuthorizedKeys /grant:r `
        "*S-1-5-18:(F)" `
        "*S-1-5-32-544:(F)" | Out-Null

    # 3. OpenSSH Server
    Step "Configuration OpenSSH Server"

    $Sshd = Join-Path $env:WINDIR `
        "System32\OpenSSH\sshd.exe"

    if (-not (Test-Path $Sshd)) {
        throw "OpenSSH Server absent. Installe-le avant de continuer."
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

# RVSH - Administrators authorized keys
Match Group administrators
    AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys
"@
    }

    & $Sshd -t

    if ($LASTEXITCODE -ne 0) {
        throw "Configuration SSH invalide."
    }

    Restart-Service sshd

    # 4. Firewall
    Step "Configuration du pare-feu"

    $Rule = Get-NetFirewallRule `
        -Name "RVSH-OpenSSH" `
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

    # 5. VMware REST API credentials
    Step "Verification des identifiants VMware API"

    Write-Host "L'API doit avoir ete configuree precedemment avec vmrest.exe -C."
    Write-Host "Le compte et le mot de passe API restent configures dans RVSH/Linux."

    # 6. Scheduled task
    Step "Configuration du demarrage automatique VMware API"

    $TaskName = "RVSH VMware REST API"

    $CurrentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name

    $Action = New-ScheduledTaskAction `
        -Execute $Vmrest `
        -Argument "-p $ApiPort"

    $Trigger = New-ScheduledTaskTrigger `
        -AtLogOn -User $CurrentUser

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

    # 7. Start API if not listening
    Step "Verification du port VMware API"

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

    Write-Host "`n========================================" -ForegroundColor Green
    Write-Host " Configuration Windows RVSH terminee " -ForegroundColor Green
    Write-Host "========================================" -ForegroundColor Green

    Write-Host "SSH : port 22"
    Write-Host "VMware REST API : port $ApiPort"
    Write-Host "Tache : $TaskName"

}
catch {
    Write-Host "`n[ERREUR] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
