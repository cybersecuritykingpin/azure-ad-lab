# Runs on a member VM through run-command. Joins the domain, then reboots.
param(
    [Parameter(Mandatory)][string]$JoinPassword,
    [string]$JoinUser = 'labadmin',
    [string]$DomainName = 'lab.example.test'
)
$ErrorActionPreference = 'Stop'

if ((Get-CimInstance Win32_ComputerSystem).PartOfDomain) {
    'ALREADY_JOINED'
    return
}

ipconfig.exe /renew | Out-Null
Clear-DnsClientCache
$cred = [pscredential]::new("$DomainName\$JoinUser", (ConvertTo-SecureString $JoinPassword -AsPlainText -Force))
Add-Computer -DomainName $DomainName -Credential $cred -Force
shutdown.exe /r /t 15 /c 'adlab: domain join' | Out-Null
'JOINED_REBOOTING'
