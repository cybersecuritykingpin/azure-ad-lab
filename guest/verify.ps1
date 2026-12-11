# Runs on dc01 as a domain user through run-command (run-as-user).
# Checks the directory and tools and prints PASS/FAIL lines.
param(
    [Parameter(Mandatory)][string]$Password,
    [ValidateSet('basic','full')][string]$Mode = 'basic'
)
$ErrorActionPreference = 'Continue'
$results = [ordered]@{}
function Check([string]$Name, [scriptblock]$Test) {
    try { $ok = [bool](& $Test); $results[$Name] = if ($ok) { 'PASS' } else { 'FAIL' } }
    catch { $results[$Name] = "FAIL: $($_.Exception.Message)" }
}

Import-Module ActiveDirectory, GroupPolicy -ErrorAction SilentlyContinue
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$domain = Get-ADDomain

Check 'Get-ADUser -Filter *' { (Get-ADUser -Filter * | Measure-Object).Count -gt 50 }
Check 'Get-GPO -All' { (Get-GPO -All | Where-Object DisplayName -eq 'Lab Baseline') }

if ($Mode -eq 'full') {
    Check 'PDC emulator is dc01' { $domain.PDCEmulator -like 'dc01.*' }
    Check 'Domain mode is 2025' { "$($domain.DomainMode)" -match '2025' }
    Check 'Recycle Bin on' { (Get-ADOptionalFeature -Filter "Name -eq 'Recycle Bin Feature'").EnabledScopes.Count -gt 0 }
    Check 'DS Changes auditing on' {
        $out = Invoke-Command -ComputerName $domain.PDCEmulator { auditpol.exe /get /subcategory:'Directory Service Changes' }
        ($out -join ' ') -match 'Success and Failure'
    }
    Check 'Simple bind on 389 refused (strong auth required)' {
        Add-Type -AssemblyName System.DirectoryServices.Protocols
        $c = [DirectoryServices.Protocols.LdapConnection]::new(
            [DirectoryServices.Protocols.LdapDirectoryIdentifier]::new($domain.PDCEmulator, 389))
        $c.AuthType = 'Basic'
        $c.SessionOptions.ProtocolVersion = 3
        $user = ($me -split '\\')[1]
        try { $c.Bind([Net.NetworkCredential]::new("$user@$($domain.DNSRoot)", $Password)); $false }
        catch {
            # PowerShell wraps a DirectoryOperationException that carries no result code,
            # so match the strongAuthRequired message.
            $e = $_.Exception
            while ($e.InnerException) { $e = $e.InnerException }
            $e -is [DirectoryServices.Protocols.DirectoryOperationException] -and $e.Message -match 'Strong authentication'
        }
        finally { $c.Dispose() }
    }
    Check 'VC++ runtime (workerd needs it)' { Test-Path "$env:SystemRoot\System32\vcruntime140_1.dll" }
    Check 'Node >= 22' { [version]((& "$env:ProgramFiles\nodejs\node.exe" --version).TrimStart('v')) -ge [version]'22.0' }
    Check 'PowerShell 7' { (& "$env:ProgramFiles\PowerShell\7\pwsh.exe" -NoProfile -Command '$PSVersionTable.PSVersion.Major') -ge 7 }
    Check 'PowerShell 5.1' { (& powershell.exe -NoProfile -Command '$PSVersionTable.PSVersion.ToString()') -like '5.1*' }
    Check 'git' { (& "$env:ProgramFiles\Git\cmd\git.exe" --version) -match 'git version' }
    Check 'RSAT AD module' { Get-Module -ListAvailable ActiveDirectory }
    Check 'GPMC module' { Get-Module -ListAvailable GroupPolicy }
}

"user: $me"
$results.GetEnumerator() | ForEach-Object { '{0,-52} {1}' -f $_.Key, $_.Value }
if ($results.Values | Where-Object { $_ -ne 'PASS' }) { 'VERIFY_FAILED' } else { 'VERIFY_PASSED' }
