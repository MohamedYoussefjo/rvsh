#Requires -RunAsAdministrator
$ErrorActionPreference = "Stop"

$TaskName = "RVSH VMware REST API"
$Vmrest = "C:\Program Files\VMware\VMware Workstation\vmrest.exe"
$WorkingDir = "C:\Program Files\VMware\VMware Workstation"

Write-Host "Configuration de la tâche planifiée RVSH..." -ForegroundColor Cyan

if (-not (Test-Path -LiteralPath $Vmrest)) {
    throw "vmrest.exe introuvable : $Vmrest"
}

$ExistingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($ExistingTask) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
}

$Action = New-ScheduledTaskAction -Execute $Vmrest -Argument "-p 8697" -WorkingDirectory $WorkingDir
$Trigger = New-ScheduledTaskTrigger -AtStartup
$Principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$Settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -RestartCount 5 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit ([TimeSpan]::Zero)

Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger -Principal $Principal -Settings $Settings -Description "Démarrage automatique de VMware REST API pour RVSH" | Out-Null

Write-Host "Tâche créée. Démarrage immédiat pour test..." -ForegroundColor Green
Start-ScheduledTask -TaskName $TaskName
Start-Sleep -Seconds 3

$Task = Get-ScheduledTask -TaskName $TaskName
Write-Host "État de la tâche : $($Task.State)"

$Listener = Get-NetTCPConnection -LocalPort 8697 -State Listen -ErrorAction SilentlyContinue
if ($Listener) {
    Write-Host "OK : le port TCP 8697 est en écoute." -ForegroundColor Green
} else {
    Write-Warning "Le port 8697 n'écoute pas encore. Diagnostic :"
    Get-ScheduledTaskInfo -TaskName $TaskName | Format-List LastRunTime, LastTaskResult
}

Write-Host "`nTest manuel du port : Test-NetConnection 127.0.0.1 -Port 8697"
