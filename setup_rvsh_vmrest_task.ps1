#Requires -RunAsAdministrator
$ErrorActionPreference = "Stop"

# RVSH - VMware REST API startup task without a Windows password.
# Run this from an elevated PowerShell session as medus, after vmrest.exe -C
# has successfully created C:\Users\medus\vmrest.cfg.

$TaskName = "RVSH VMware REST API"
$Vmrest = "C:\Program Files\VMware\VMware Workstation\vmrest.exe"
$VmwareDir = Split-Path -Parent $Vmrest
$ApiPort = 8697
$SourceConfig = Join-Path $env:USERPROFILE "vmrest.cfg"
$SystemProfile = Join-Path $env:WINDIR "System32\config\systemprofile"
$SystemConfig = Join-Path $SystemProfile "vmrest.cfg"

function Stop-WithMessage([string]$Message) {
    Write-Error $Message
    exit 1
}

Write-Host "=== RVSH VMware REST API : configuration sans mot de passe Windows ===" -ForegroundColor Cyan

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Stop-WithMessage "Ouvre PowerShell avec Exécuter en tant qu'administrateur."
}

if (-not (Test-Path -LiteralPath $Vmrest)) {
    Stop-WithMessage "vmrest.exe introuvable : $Vmrest"
}

if (-not (Test-Path -LiteralPath $SourceConfig)) {
    Stop-WithMessage "Fichier REST introuvable : $SourceConfig. Lance d'abord vmrest.exe -C avec le compte medus."
}

Write-Host "Compte courant : $($identity.Name)"
Write-Host "Configuration REST source trouvée : $SourceConfig" -ForegroundColor Green

Write-Host "`n[1/4] Copie de la configuration REST vers le profil SYSTEM..." -ForegroundColor Cyan
New-Item -ItemType Directory -Path $SystemProfile -Force | Out-Null
Copy-Item -LiteralPath $SourceConfig -Destination $SystemConfig -Force

# Restrict the copied credential file to SYSTEM and local Administrators.
