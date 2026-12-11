# Runs on dc01 through run-command. Builds a new WS2025 forest, then reboots.
# Safe to run again: after promotion it only re-applies the forest settings.
param(
    [Parameter(Mandatory)][string]$SafeModePassword,
    [string]$DomainName = 'lab.example.test',
    [string]$NetbiosName = 'LAB'
)
$ErrorActionPreference = 'Stop'

$isDc = (Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4
if (-not $isDc) {
    Install-WindowsFeature AD-Domain-Services, DNS -IncludeManagementTools | Out-Null
    Import-Module ADDSDeployment
    Install-ADDSForest `
        -DomainName $DomainName `
        -DomainNetbiosName $NetbiosName `
        -ForestMode Win2025 `
        -DomainMode Win2025 `
        -InstallDns `
        -SafeModeAdministratorPassword (ConvertTo-SecureString $SafeModePassword -AsPlainText -Force) `
        -NoRebootOnCompletion `
        -Force | Out-Null
    # Reboot after run-command returns, so the call does not hang.
    shutdown.exe /r /t 15 /c 'adlab: forest promotion' | Out-Null
    'PROMOTED_REBOOTING'
    return
}

# Post-promotion settings, all idempotent.
Import-Module ActiveDirectory

# Pick up the VNet DNS (this DC) from DHCP.
ipconfig.exe /renew | Out-Null

# Forward everything this DC is not authoritative for to Azure DNS.
$fwd = (Get-DnsServerForwarder).IPAddress.IPAddressToString
if ($fwd -notcontains '168.63.129.16') {
    Set-DnsServerForwarder -IPAddress '168.63.129.16' -PassThru | Out-Null
}

# AD Recycle Bin.
$rb = Get-ADOptionalFeature -Filter "Name -eq 'Recycle Bin Feature'"
if (-not $rb.EnabledScopes) {
    Enable-ADOptionalFeature 'Recycle Bin Feature' -Scope ForestOrConfigurationSet `
        -Target (Get-ADForest).Name -Confirm:$false
}

# Directory Service Changes auditing (event 5136 and friends).
auditpol.exe /set /subcategory:"Directory Service Changes" /success:enable /failure:enable | Out-Null

'DC_CONFIGURED'
