# Runs as SYSTEM through run-command. Runs another script as a domain user through
# a one-shot scheduled task, then prints its output. run-command's own run-as is
# unreliable on a DC, so build.ps1 uses this instead.
param(
    [Parameter(Mandatory)][string]$User,
    [Parameter(Mandatory)][string]$Password,
    [Parameter(Mandatory)][string]$ScriptB64,
    [string]$ArgsB64 = 'e30='   # base64 of {}
)
$ErrorActionPreference = 'Stop'

$id = [guid]::NewGuid().ToString('N').Substring(0, 8)
$dir = "C:\adlab-runas\$id"
New-Item -ItemType Directory -Force -Path $dir | Out-Null
# Only SYSTEM, Administrators and the target user can see the args file (it may hold a password).
icacls.exe $dir /inheritance:r /grant:r 'SYSTEM:(OI)(CI)F' 'Administrators:(OI)(CI)F' "${User}:(OI)(CI)M" | Out-Null

$utf8 = [Text.Encoding]::UTF8
[IO.File]::WriteAllText("$dir\script.ps1", $utf8.GetString([Convert]::FromBase64String($ScriptB64)))
[IO.File]::WriteAllText("$dir\args.json", $utf8.GetString([Convert]::FromBase64String($ArgsB64)))
@'
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$h = @{}
(Get-Content "$dir\args.json" -Raw | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $h[$_.Name] = $_.Value }
Remove-Item "$dir\args.json" -Force
& "$dir\script.ps1" @h *> "$dir\out.txt"
'@ | Set-Content "$dir\runner.ps1" -Encoding UTF8

$task = "adlab-runas-$id"
$action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$dir\runner.ps1`""
Register-ScheduledTask -TaskName $task -Action $action -User $User -Password $Password -RunLevel Highest | Out-Null
try {
    Start-ScheduledTask -TaskName $task
    $deadline = (Get-Date).AddMinutes(20)
    do {
        Start-Sleep 3
        $info = Get-ScheduledTaskInfo -TaskName $task
        $state = (Get-ScheduledTask -TaskName $task).State
    } while ($state -eq 'Running' -and (Get-Date) -lt $deadline)
    if (Test-Path "$dir\out.txt") { Get-Content "$dir\out.txt" -Raw }
    "RUNAS_EXIT: $($info.LastTaskResult)"
} finally {
    Unregister-ScheduledTask -TaskName $task -Confirm:$false
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
}
