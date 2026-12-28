#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Configure VMware Workstation REST API for RVSH on Windows.
.DESCRIPTION
  - Must be run from an elevated PowerShell session of the Windows account
    that will own vmrest.cfg (for this setup: medus).
  - Runs vmrest.exe -C interactively so VMware can save REST API credentials
    in the current user's %USERPROFILE%\vmrest.cfg.
  - Creates/replaces a Scheduled Task that starts vmrest.exe at Windows startup
    under the same Windows account, even when that account is not logged on.
  - Optionally installs/configures OpenSSH Server and the RVSH public key.
#>

$ErrorActionPreference = "Stop"

$TaskName = "RVSH VMware REST API"
$Vmrest = "C:\Program Files\VMware\VMware Workstation\vmrest.exe"
$VmwareDir = Split-Path -Parent $Vmrest
$Port = 8697
$SshPort = 22

function Write-Step([string]$Message) {
    Write-Host "`n=== $Message ===" -ForegroundColor Cyan
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdministrator)) {
    throw "Relance PowerShell avec 'Exécuter en tant qu'administrateur'."
}

$CurrentUser = [Security.Principal.WindowsIdentity]::GetCurrent().Name
Write-Host "Compte Windows courant : $CurrentUser" -ForegroundColor Yellow
Write-Host "Profil Windows : $env:USERPROFILE"

if ($env:USERNAME -ne "medus") {
    $answer = Read-Host "Le compte attendu est 'medus'. Continuer avec '$env:USERNAME' ? (oui/non)"
    if ($answer -ne "oui") {
        throw "Arrêt. Ouvre PowerShell en administrateur avec le compte Windows medus."
    }
}

Write-Step "1. Vérification de VMware Workstation REST API"
if (-not (Test-Path -LiteralPath $Vmrest)) {
    throw "vmrest.exe introuvable : $Vmrest. Modifie la variable `$Vmrest si VMware est installé ailleurs."
}
Write-Host "Trouvé : $Vmrest" -ForegroundColor Green

Write-Step "2. Configuration des identifiants REST VMware"
$CredentialFile = Join-Path $env:USERPROFILE "vmrest.cfg"

if (Test-Path -LiteralPath $CredentialFile) {
    Write-Host "Un fichier vmrest.cfg existe déjà : $CredentialFile" -ForegroundColor Yellow
    $update = Read-Host "Veux-tu reconfigurer les identifiants REST avec vmrest.exe -C ? (oui/non)"
} else {
    $update = "oui"
}

if ($update -eq "oui") {
    Write-Host "VMware va demander un nom d'utilisateur et un mot de passe REST." -ForegroundColor Yellow
    Write-Host "Ces identifiants sont distincts du compte Windows."
    Push-Location $VmwareDir
    try {
        & $Vmrest -C
        if ($LASTEXITCODE -ne 0) {
            throw "vmrest.exe -C a retourné le code $LASTEXITCODE."
        }
    } finally {
        Pop-Location
    }
} elseif (-not (Test-Path -LiteralPath $CredentialFile)) {
    throw "Aucun vmrest.cfg trouvé. Il faut configurer les identifiants avec vmrest.exe -C."
}

if (-not (Test-Path -LiteralPath $CredentialFile)) {
    throw "Le fichier $CredentialFile n'a pas été créé. Vérifie que vmrest.exe -C s'est terminé correctement."
}
Write-Host "Fichier de configuration REST présent : $CredentialFile" -ForegroundColor Green

Write-Step "3. Configuration facultative de la clé SSH RVSH"
$PublicKey = Read-Host "Colle la clé publique SSH RVSH (Entrée pour ignorer cette étape)"
if (-not [string]::IsNullOrWhiteSpace($PublicKey)) {
    if ($PublicKey -notmatch '^ssh-(ed25519|rsa|ecdsa)\s+') {
        throw "Format de clé publique SSH non reconnu."
    }

    $SshCapability = Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
    if ($SshCapability.State -ne "Installed") {
        Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 | Out-Null
    }

    Set-Service -Name sshd -StartupType Automatic
    Start-Service -Name sshd

    $IsAdmin = ([Security.Principal.WindowsPrincipal]::new(
        [Security.Principal.WindowsIdentity]::GetCurrent()
    )).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

    if ($IsAdmin) {
        $AuthorizedKeys = Join-Path $env:ProgramData "ssh\administrators_authorized_keys"
        $SshConfig = Join-Path $env:ProgramData "ssh\sshd_config"

        if (-not (Test-Path -LiteralPath $AuthorizedKeys)) {
            New-Item -ItemType File -Path $AuthorizedKeys -Force | Out-Null
        }

        $existing = Get-Content -LiteralPath $AuthorizedKeys -ErrorAction SilentlyContinue
        if ($existing -notcontains $PublicKey) {
            Add-Content -LiteralPath $AuthorizedKeys -Value $PublicKey
        }

        & icacls.exe $AuthorizedKeys /inheritance:r | Out-Null
        & icacls.exe $AuthorizedKeys /grant:r "*S-1-5-18:(F)" "*S-1-5-32-544:(F)" | Out-Null

        $configText = Get-Content -LiteralPath $SshConfig -Raw
        if ($configText -notmatch '(?im)^\s*Match\s+Group\s+administrators\s*$') {
            Add-Content -LiteralPath $SshConfig -Value "`r`nMatch Group administrators`r`n    AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`r`n"
        } elseif ($configText -notmatch '(?im)^\s*AuthorizedKeysFile\s+__PROGRAMDATA__/ssh/administrators_authorized_keys\s*$') {
            Add-Content -LiteralPath $SshConfig -Value "`r`nMatch Group administrators`r`n    AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys`r`n"
        }

        & "$env:WINDIR\System32\OpenSSH\sshd.exe" -t
        if ($LASTEXITCODE -ne 0) {
            throw "La configuration sshd_config est invalide. Vérifie $SshConfig."
        }

        Restart-Service -Name sshd
    }

    if (-not (Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue)) {
        New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" `
            -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort $SshPort | Out-Null
    }

    Write-Host "OpenSSH et la clé publique ont été configurés." -ForegroundColor Green
} else {
    Write-Host "Étape SSH ignorée : la configuration SSH existante est conservée." -ForegroundColor Yellow
}

Write-Step "4. Création de la tâche planifiée au démarrage"
Write-Host "La tâche utilisera le même compte Windows que vmrest.cfg : $CurrentUser"
Write-Host "Windows demande le mot de passe du compte pour exécuter la tâche sans session ouverte."
$WindowsPassword = Read-Host "Mot de passe Windows du compte $CurrentUser" -AsSecureString
$BSTR = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($WindowsPassword)
try {
    $PlainPassword = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($BSTR)
} finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($BSTR)
}

$Action = New-ScheduledTaskAction -Execute $Vmrest -Argument "-p $Port" -WorkingDirectory $VmwareDir
$Trigger = New-ScheduledTaskTrigger -AtStartup
$Principal = New-ScheduledTaskPrincipal -UserId $CurrentUser -LogonType Password -RunLevel Highest
$Settings = New-ScheduledTaskSettingsSet -StartWhenAvailable `
    -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew

$ExistingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($ExistingTask) {
    Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}

Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger `
    -Principal $Principal -Settings $Settings -User $CurrentUser `
    -Password $PlainPassword `
    -Description "Démarrage automatique de VMware Workstation REST API pour RVSH" | Out-Null

$PlainPassword = $null
$WindowsPassword = $null

Write-Step "5. Démarrage et vérification"
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 4

$TaskInfo = Get-ScheduledTaskInfo -TaskName $TaskName
$Task = Get-ScheduledTask -TaskName $TaskName

Write-Host "Tâche : $($Task.TaskName)"
Write-Host "État : $($Task.State)"
Write-Host "Dernier résultat : $($TaskInfo.LastTaskResult)"

$Listener = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
if ($Listener) {
    Write-Host "OK : le port TCP $Port écoute." -ForegroundColor Green
} else {
    Write-Warning "Le port $Port n'écoute pas encore."
    Write-Host "Consulte Get-ScheduledTaskInfo -TaskName '$TaskName'"
    Write-Host "Puis vérifie que vmrest.cfg est bien dans $env:USERPROFILE"
}

Write-Host "`nConfiguration terminée."
Write-Host "Après redémarrage, teste : Test-NetConnection 127.0.0.1 -Port $Port"
Write-Host "Le compte Windows utilisé par la tâche doit conserver l'accès au fichier vmrest.cfg."
