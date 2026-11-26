# Registers (or re-registers) the "LingOS daily build" Scheduled Task: runs
# live\daily-build.ps1 every day at -At (default 04:00), as the current user
# (the Arch WSL distro, rustup and cargo are per-user, so not SYSTEM). If the
# PC was off or asleep at that time, it runs as soon as it can. The script
# itself does nothing when the sources haven't changed since the last build.
#
#   powershell -File live\install-daily-build.ps1 [-At 04:00]
#   powershell -File live\install-daily-build.ps1 -Remove
param([string]$At = "04:00", [switch]$Remove)
$ErrorActionPreference = "Stop"
$TaskName = "LingOS daily build"

if ($Remove) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "removed '$TaskName'"; return
}

$Script = Join-Path $PSScriptRoot "daily-build.ps1"
$LingOS = Split-Path -Parent $PSScriptRoot
$action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Script`"" `
    -WorkingDirectory $LingOS
$trigger = New-ScheduledTaskTrigger -Daily -At $At
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 8)
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings `
    -Principal $principal -Description "Rebuilds the LingOS ISO / Pi images when sources changed, boot-tests them, publishes to os.ling-lang.org (live\daily-build.ps1)" -Force | Out-Null
$t = Get-ScheduledTask -TaskName $TaskName | Get-ScheduledTaskInfo
Write-Host "registered '$TaskName': daily at $At, next run $($t.NextRunTime)"
