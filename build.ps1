#!/usr/bin/env pwsh
# Builds (or re-converges) the lab. Every step checks state first, so re-running is safe.
# Passwords come from the macOS Keychain (see setup.sh) or ADLAB_ADMIN_PASSWORD / ADLAB_USER_PASSWORD.
param(
    [string]$ResourceGroup = 'rg-adlab',
    [string]$Location = 'eastus2',
    [switch]$Arm,
    [switch]$SkipSeed
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = $PSScriptRoot
$dcIp = '10.0.0.4'

function Get-Secret([string]$Service, [string]$EnvName) {
    $v = [Environment]::GetEnvironmentVariable($EnvName)
    if (-not $v) { $v = & security find-generic-password -a adlab -s $Service -w 2>$null }
    if (-not $v) { throw "No password for $Service. Run ./setup.sh or set $EnvName." }
    $v
}
$adminPw = Get-Secret 'adlab-admin' 'ADLAB_ADMIN_PASSWORD'
$userPw = Get-Secret 'adlab-user' 'ADLAB_USER_PASSWORD'

function Step([string]$Msg) { Write-Host "`n==> $Msg" -ForegroundColor Cyan }

# Runs a script on a VM with managed run-command, waits, prints and returns its output.
function Invoke-Guest {
    param(
        [string]$Vm,
        [string]$ScriptPath,
        [string]$Inline,
        [hashtable]$Protected = @{},
        [int]$TimeoutSec = 3600
    )
    $name = "adlab-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
    $script = if ($ScriptPath) { Get-Content -Raw $ScriptPath } else { $Inline }
    $azArgs = @('vm', 'run-command', 'create', '-g', $ResourceGroup, '--vm-name', $Vm, '--name', $name,
        '--script', $script, '--timeout-in-seconds', $TimeoutSec, '--async-execution', 'false', '-o', 'none')
    if ($Protected.Count) {
        $azArgs += '--protected-parameters'
        $Protected.GetEnumerator() | ForEach-Object { $azArgs += "$($_.Key)=$($_.Value)" }
    }
    try {
        & az @azArgs 2>$null | Out-Null
    } catch { }
    $iv = az vm run-command show -g $ResourceGroup --vm-name $Vm --name $name --instance-view `
        --query instanceView -o json | ConvertFrom-Json
    try { az vm run-command delete -g $ResourceGroup --vm-name $Vm --name $name --yes --no-wait -o none 2>$null } catch { }
    if ($iv.output) { Write-Host $iv.output.Trim() }
    if ($iv.executionState -ne 'Succeeded' -or $iv.exitCode -ne 0) {
        throw "run-command on $Vm failed ($($iv.executionState), exit $($iv.exitCode)): $($iv.error)"
    }
    $iv.output
}

# Runs a script on a VM as a domain user, through guest/run-as.ps1 (a one-shot scheduled task).
function Invoke-GuestAs([string]$Vm, [string]$ScriptPath, [string]$User, [string]$Password, [hashtable]$ScriptArgs = @{}) {
    $b64 = { param($t) [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($t)) }
    $out = Invoke-Guest -Vm $Vm -ScriptPath "$root/guest/run-as.ps1" -Protected @{
        User      = $User
        Password  = $Password
        ScriptB64 = (& $b64 (Get-Content -Raw $ScriptPath))
        ArgsB64   = (& $b64 (ConvertTo-Json -Compress -InputObject $ScriptArgs))
    }
    if ($out -notmatch 'RUNAS_EXIT: 0\b') { throw "$ScriptPath as $User did not exit 0" }
    $out
}

# Polls a VM with a tiny script until it prints READY.
function Wait-Guest([string]$Vm, [string]$Check, [int]$Minutes = 20) {
    $deadline = (Get-Date).AddMinutes($Minutes)
    Start-Sleep 60
    while ((Get-Date) -lt $deadline) {
        try {
            $out = Invoke-Guest -Vm $Vm -Inline "try { if ($Check) { 'READY' } else { 'WAIT' } } catch { 'WAIT' }" -TimeoutSec 300
            if ($out -match 'READY') { return }
        } catch { Write-Host "  (not ready: $($_.Exception.Message))" }
        Start-Sleep 30
    }
    throw "$Vm not ready after $Minutes minutes: $Check"
}

function Deploy([string[]]$Dns) {
    $myIp = (Invoke-RestMethod https://api.ipify.org).Trim()
    $dnsJson = if ($Dns) { ConvertTo-Json -Compress -InputObject @($Dns) } else { '[]' }
    az deployment group create -g $ResourceGroup -n adlab -f "$root/infra/main.bicep" -o none `
        -p rdpSourceCidr="$myIp/32" adminPassword=$adminPw vnetDnsServers=$dnsJson deployArm=$($Arm.IsPresent.ToString().ToLower())
}

Step "Resource group $ResourceGroup in $Location"
az group create -n $ResourceGroup -l $Location -o none

$currentDns = try { az network vnet show -g $ResourceGroup -n vnet-lab --query dhcpOptions.dnsServers -o tsv 2>$null } catch { '' }
$dnsReady = "$currentDns" -match [regex]::Escape($dcIp)

Step 'Deploying infrastructure (Bicep)'
Deploy $(if ($dnsReady) { @($dcIp) } else { @() })

Step 'Starting VMs'
az vm start --ids (az vm list -g $ResourceGroup --query '[].id' -o tsv) -o none

Step 'dc01: promote to new forest'
$out = Invoke-Guest -Vm dc01 -ScriptPath "$root/guest/dc-promote.ps1" -Protected @{ SafeModePassword = $adminPw }
if ($out -match 'PROMOTED_REBOOTING') {
    Step 'dc01: waiting for AD after reboot'
    Wait-Guest dc01 '(Get-ADDomain -Server localhost -ErrorAction Stop).PDCEmulator' 30
}

if (-not $dnsReady) {
    Step "Pointing VNet DNS at $dcIp"
    Deploy @($dcIp)
}

Step 'dc01: DNS forwarder, Recycle Bin, DS Changes auditing'
Invoke-Guest -Vm dc01 -ScriptPath "$root/guest/dc-promote.ps1" -Protected @{ SafeModePassword = $adminPw } | Out-Null

Step 'dc01: install GPMC, Node 22, PowerShell 7, git'
Invoke-Guest -Vm dc01 -ScriptPath "$root/guest/tools.ps1" | Out-Null

if ($Arm) {
    Step 'arm01: join domain'
    $out = Invoke-Guest -Vm arm01 -ScriptPath "$root/guest/member-join.ps1" -Protected @{ JoinPassword = $adminPw }
    if ($out -match 'JOINED_REBOOTING') {
        Wait-Guest arm01 '(Get-CimInstance Win32_ComputerSystem).PartOfDomain' 15
    }
    Step 'arm01: install RSAT, Node 22, PowerShell 7, git'
    Invoke-Guest -Vm arm01 -ScriptPath "$root/guest/tools.ps1" | Out-Null
    Step 'arm01: does workerd run on Windows on Arm?'
    Invoke-Guest -Vm arm01 -ScriptPath "$root/guest/workerd-arm-check.ps1" | Out-Null
}

if (-not $SkipSeed) {
    Step 'dc01: seed directory'
    Invoke-Guest -Vm dc01 -ScriptPath "$root/guest/seed.ps1" -Protected @{ AdminAccountPassword = $userPw } | Out-Null

    Step 'dc01: verify as LAB\lab.da'
    $v1 = Invoke-GuestAs dc01 "$root/guest/verify.ps1" 'LAB\lab.da' $userPw @{ Password = $userPw; Mode = 'full' }
    Step 'dc01: verify as LAB\lab.delegated'
    $v2 = Invoke-GuestAs dc01 "$root/guest/verify.ps1" 'LAB\lab.delegated' $userPw @{ Password = $userPw }
    if ("$v1$v2" -match 'VERIFY_FAILED') { Write-Warning 'Some checks failed; see above.' }
}

$ip = az network public-ip show -g $ResourceGroup -n pip-dc01 --query ipAddress -o tsv
Step "Done. RDP to $ip as LAB\labadmin, LAB\lab.da or LAB\lab.delegated."
