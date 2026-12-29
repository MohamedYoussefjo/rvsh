#Requires -RunAsAdministrator
$ErrorActionPreference = "Stop"

# RVSH - VMware Workstation REST API setup
# Run in elevated PowerShell as the Windows account that owns vmrest.cfg (normally medus).
# The VMware REST credentials configured by vmrest.exe -C are NOT the Windows password.

$TaskName = "RVSH VMware REST API"
$Vmrest = "C:\Program Files\VMware\VMware Workstation\vmrest.exe"
$VmwareDir = Split-Path -Parent $Vmrest
$ApiPort = 8697
$SshPort = 22

function Step([string]$Message) {
    Write-Host "`n=== $Message ===" -ForegroundColor Cyan
}

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Relance PowerShell avec Exécuter en tant qu'administrateur."
}

$CurrentUser = $identity.Name
$CredentialFile = Join-Path $env:USERPROFILE "vmrest.cfg"
Write-Host "Compte Windows : $CurrentUser"
Write-Host "Profil : $env:USERPROFILE"

if ($env:USERNAME -ne "medus") {
    $answer = Read-Host "Le compte attendu est medus. Continuer avec $CurrentUser ? (oui/non)"
    if ($answer -ne "oui") { throw "Relance le script avec le compte Windows medus." }
}

Step "1. Vérification de vmrest.exe"
if (-not (Test-Path -LiteralPath $Vmrest)) {
    throw "vmrest.exe introuvable : $Vmrest"
}
Write-Host "vmrest.exe trouvé." -ForegroundColor Green

Step "2. Configuration des identifiants REST VMware"
if (Test-Path -LiteralPath $CredentialFile) {
    Write-Host "Configuration existante : $CredentialFile"
    $configure = Read-Host "Reconfigurer les identifiants REST avec vmrest.exe -C ? (oui/non)"
} else {
    Write-Host "Aucun vmrest.cfg trouvé. Configuration initiale requise."
    $configure = "oui"
}
if ($configure -eq "oui") {
    Write-Host "Saisis les identifiants REST demandés par VMware. Ils sont distincts du compte Windows." -ForegroundColor Yellow
    Push-Location $VmwareDir
    try {
        & $Vmrest -C
        if ($LASTEXITCODE -ne 0) { throw "vmrest.exe -C a échoué (code $LASTEXITCODE)." }
    } finally {
        Pop-Location
    }
}
if (-not (Test-Path -LiteralPath $CredentialFile)) {
    throw "Fichier vmrest.cfg absent : $CredentialFile. Vérifie vmrest.exe -C."
}
Write-Host "Fichier vmrest.cfg présent." -ForegroundColor Green

Step "3. Configuration facultative d'OpenSSH et de la clé RVSH"
$PublicKey = Read-Host "Colle la clé publique SSH RVSH (Entrée pour ignorer cette étape)"
if (-not [string]::IsNullOrWhiteSpace($PublicKey)) {
    if ($PublicKey -notmatch '^ssh-(ed25519|rsa|ecdsa)\s+') {
        throw "Format de clé publique SSH non reconnu."
    }

    $cap = Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
    if ($cap.State -ne "Installed") {
        Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 | Out-Null
    }
    Set-Service sshd -StartupType Automatic
    Start-Service sshd

    $AuthorizedKeys = Join-Path $env:ProgramData "ssh\administrators_authorized_keys"
    $SshConfig = Join-Path $env:ProgramData "ssh\sshd_config"
    if (-not (Test-Path -LiteralPath $AuthorizedKeys)) {
        New-Item -ItemType File -Path $AuthorizedKeys -Force | Out-Null
    }
    $keys = @(Get-Content -LiteralPath $AuthorizedKeys -ErrorAction SilentlyContinue)
    if ($keys -notcontains $PublicKey) {
        Add-Content -LiteralPath $AuthorizedKeys -Value $PublicKey
    }

    & icacls.exe $AuthorizedKeys /inheritance:r | Out-Null
    & icacls.exe $AuthorizedKeys /grant:r "*S-1-5-18:(F)" "*S-1-5-32-544:(F)" | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Échec de configuration des ACL de administrators_authorized_keys." }

    $config = Get-Content -LiteralPath $SshConfig -Raw
    if ($config -notmatch '(?im)^\s*Match\s+Group\s+administrators\s*$') {
        Add-Content -LiteralPath $SshConfig -Value "`r`nMatch Group administrators`r`n    AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`r`n"
    }
    & "$env:WINDIR\System32\OpenSSH\sshd.exe" -t
    if ($LASTEXITCODE -ne 0) { throw "sshd_config invalide : $SshConfig" }
    Restart-Service sshd

    if (-not (Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" `
            -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort $SshPort | Out-Null
    }
    Write-Host "OpenSSH et clé publique configurés." -ForegroundColor Green
} else {
    Write-Host "Configuration SSH ignorée ; les réglages existants sont conservés." -ForegroundColor Yellow
}

Step "4. Création de la tâche planifiée au démarrage"
Write-Host "La tâche s'exécutera sous $CurrentUser pour accéder à son vmrest.cfg."
Write-Host "Utilise le vrai mot de passe Windows, pas le PIN Windows Hello." -ForegroundColor Yellow
$SecurePassword = Read-Host "Mot de passe Windows de $CurrentUser" -AsSecureString

$BSTR = [IntPtr]::Zero
$PlainPassword = $null
try {
    $BSTR = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($SecurePassword)
    $PlainPassword = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($BSTR)

    $Action = New-ScheduledTaskAction -Execute $Vmrest -Argument "-p $ApiPort" -WorkingDirectory $VmwareDir
    $Trigger = New-ScheduledTaskTrigger -AtStartup
    $Settings = New-ScheduledTaskSettingsSet -StartWhenAvailable `
        -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew

    # FIX: use -User/-Password/-RunLevel only. Do NOT pass -Principal here.
    Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger `
        -Settings $Settings -User $CurrentUser -Password $PlainPassword `
        -RunLevel Highest -Description "Démarrage automatique de VMware REST API pour RVSH" `
        -Force | Out-Null
} finally {
    if ($BSTR -ne [IntPtr]::Zero) {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)
    }
    $PlainPassword = $null
    $SecurePassword = $null
}

Write-Host "Tâche planifiée enregistrée." -ForegroundColor Green

Step "5. Démarrage et vérification"
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 5
$Task = Get-ScheduledTask -TaskName $TaskName
$Info = Get-ScheduledTaskInfo -TaskName $TaskName
Write-Host "Tâche : $($Task.TaskName)"
Write-Host "État : $($Task.State)"
Write-Host "Dernière exécution : $($Info.LastRunTime)"
Write-Host "Code résultat : $($Info.LastTaskResult)"

$Listener = Get-NetTCPConnection -LocalPort $ApiPort -State Listen -ErrorAction SilentlyContinue
if ($Listener) {
    Write-Host "OK : TCP $ApiPort est en écoute." -ForegroundColor Green
} else {
    Write-Warning "TCP $ApiPort n'écoute pas encore. Vérifie la tâche et le fichier $CredentialFile."
    Get-ScheduledTaskInfo -TaskName $TaskName | Format-List LastRunTime, LastTaskResult
}
Write-Host "`nTest : Test-NetConnection 127.0.0.1 -Port $ApiPort"
